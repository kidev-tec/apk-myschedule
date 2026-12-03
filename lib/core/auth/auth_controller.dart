import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../api/api_client.dart';
import '../api/api_error.dart';
import '../storage/onboarding_store.dart';
import 'auth_gate.dart';
import 'saved_credentials.dart';

class AuthState {
  final User? user;
  final String? idToken;
  final bool isLoading;
  final String? error;

  /// Abrindo o app: o Firebase ainda não disse se há sessão salva.
  final bool isResolving;

  const AuthState({
    this.user,
    this.idToken,
    this.isLoading = false,
    this.error,
    this.isResolving = false,
  });

  AuthState copyWith(
      {User? user, String? idToken, bool? isLoading, String? error}) {
    return AuthState(
      user: user ?? this.user,
      idToken: idToken ?? this.idToken,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }

  bool get isAuthenticated => user != null && idToken != null;
}

class AuthController extends StateNotifier<AuthState> {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final GoogleSignIn _googleSignIn = GoogleSignIn();
  final ApiClient _api;

  /// Cadastro em andamento: o listener espera o nome chegar ao Firebase antes
  /// de liberar o app, senão a conta nasce sem nome no servidor.
  Completer<void>? _signup;

  /// Construtor pra testes: pula o listener de authStateChanges (que toca
  /// Firebase nativo — impossível em testes unit/widget). Estado inicial
  /// injetado. Só expõe o state, métodos reais não são chamados nos tests.
  AuthController.forTest({AuthState? initial, ApiClient? api})
      : _api = api ?? ApiClient(),
        super(initial ?? const AuthState());

  AuthController()
      : _api = ApiClient(),
        super(const AuthState(isResolving: true)) {
    _initAuthListener();
  }

  void _initAuthListener() {
    _auth.authStateChanges().listen((User? user) async {
      if (user != null) {
        await _signup?.future;
        try {
          // getIdToken() usa cache se estiver fresco — getIdToken(true)
          // força refresh na rede e pendura o state se a rede oscilar.
          final token = await user.getIdToken().timeout(
                    const Duration(seconds: 8),
                    onTimeout: () => throw Exception('getIdToken timeout'),
                  ) ??
              '';
          await _api.storeTokens(token, ''); // refresh handled by Firebase
          state = state.copyWith(user: user, idToken: token, isLoading: false);
        } catch (e) {
          if (sessionEnded(e)) {
            state =
                const AuthState(error: 'Sua sessão expirou. Entre novamente.');
            await _auth.signOut();
          } else {
            // Rede oscilando ao abrir (token venceu): segue logado. A API
            // renova o token no próximo 401 (ver api_client.dart).
            state = state.copyWith(user: user, idToken: '', isLoading: false);
          }
        }
      } else {
        await _api.clearTokens();
        state = const AuthState();
        // a flag é do aparelho: não pode valer para a próxima conta
        await OnboardingStore.reset();
      }
    });
  }

  Future<void> signInWithEmail(String email, String password) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      await _auth.signInWithEmailAndPassword(email: email, password: password);
    } on FirebaseAuthException catch (e) {
      state = state.copyWith(isLoading: false, error: _friendlyError(e.code));
      rethrow;
    }
  }

  Future<void> createAccount(String email, String password,
      {String? name}) async {
    state = state.copyWith(isLoading: true, error: null);
    final signup = _signup = Completer<void>();
    try {
      final cred = await _auth.createUserWithEmailAndPassword(
          email: email, password: password);
      // nome do prestador: seta no Firebase (a API lê de lá ao criar a conta
      // no Postgres) e no perfil local na mesma hora.
      if (name != null && name.trim().isNotEmpty) {
        await _bestEffort('nome', () async {
          await cred.user?.updateDisplayName(name.trim());
          await cred.user?.reload();
        });
      }
      signup.complete();
      await _bestEffort('verificação',
          () async => _auth.currentUser?.sendEmailVerification());
    } on FirebaseAuthException catch (e) {
      state = state.copyWith(isLoading: false, error: _friendlyError(e.code));
      rethrow;
    } finally {
      if (!signup.isCompleted) signup.complete();
      _signup = null;
    }
  }

  /// A conta já existe: falha ou demora aqui não pode travar a entrada.
  Future<void> _bestEffort(String what, Future<void> Function() run) async {
    try {
      await run().timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('[cadastro] $what falhou: $e');
    }
  }

  /// Envia e-mail de redefinição de senha (Firebase cuida do fluxo todo).
  Future<void> sendPasswordReset(String email) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      await _auth.sendPasswordResetEmail(email: email);
      state = state.copyWith(isLoading: false);
    } on FirebaseAuthException catch (e) {
      state = state.copyWith(isLoading: false, error: _friendlyError(e.code));
      rethrow;
    }
  }

  /// Exclui a conta: dados no Postgres (DELETE /auth/account) + registro
  /// no Firebase. Requer re-autenticação recente do Firebase — se o token
  /// estiver velho o servidor mantém Postgres limpo e o Firebase pode
  /// falhar; nesse caso o usuário sai com conta órfã inutilizável.
  Future<void> deleteAccount() async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      try {
        await _api.dio.delete('/auth/account');
      } catch (e) {
        // se o servidor falhar, não exclui o auth (evita órfão invertido) e
        // mostra o motivo que ele deu (ex.: assinatura não cancelada)
        state = state.copyWith(isLoading: false, error: humanError(e));
        return;
      }
      await _auth.currentUser?.delete();
      await SavedCredentials.clear();
      state = const AuthState();
    } on FirebaseAuthException catch (e) {
      // requires-recent-login: pede login de novo e retry (fluxo do app
      // orienta: sair e entrar antes de excluir)
      state = state.copyWith(
        isLoading: false,
        error: e.code == 'requires-recent-login'
            ? 'Por segurança, saia da conta e entre novamente antes de excluir.'
            : _friendlyError(e.code),
      );
      rethrow;
    }
  }

  Future<void> signInWithGoogle() async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();
      if (googleUser == null) {
        state = state.copyWith(isLoading: false);
        return; // user cancelled
      }
      final GoogleSignInAuthentication googleAuth =
          await googleUser.authentication;
      final credential = GoogleAuthProvider.credential(
        accessToken: googleAuth.accessToken,
        idToken: googleAuth.idToken,
      );
      await _auth.signInWithCredential(credential);
    } catch (e) {
      // a causa fica só no log; o usuário vê a mensagem em português
      debugPrint('[login] Google falhou: $e');
      state = state.copyWith(
          isLoading: false,
          error: 'Falha no login com Google. Tente novamente.');
      rethrow;
    }
  }

  Future<void> signOut() async {
    await _googleSignIn.signOut();
    await _auth.signOut();
  }

  String _friendlyError(String code) {
    switch (code) {
      case 'weak-password':
        return 'Senha muito curta. Mínimo 8 caracteres.';
      case 'email-already-in-use':
        return 'Este e-mail já tem conta. Faça login ou recupere a senha.';
      case 'invalid-email':
        return 'E-mail inválido.';
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
        return 'E-mail ou senha incorretos.';
      case 'network-request-failed':
        return 'Sem internet. Verifique a conexão.';
      default:
        return 'Erro ao acessar a conta. Tente novamente.';
    }
  }
}

final authControllerProvider =
    StateNotifierProvider<AuthController, AuthState>((ref) {
  return AuthController();
});
