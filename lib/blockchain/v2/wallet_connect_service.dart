import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:url_launcher/url_launcher.dart';
import 'package:walletconnect_flutter_v2/walletconnect_flutter_v2.dart';

import 'escrow_v2_config.dart';
import 'escrow_v2_errors.dart';
import 'escrow_v2_ports.dart';

/// Connects the user's own wallet through WalletConnect and asks it to sign transactions (task 2.1).
/// The app never sees a private key: it sends a request, the wallet shows it, the user approves or rejects.
class WalletConnectService implements TxSender {
  WalletConnectService({
    this.config = const EscrowV2Config(),
    this.projectId = const String.fromEnvironment('WC_PROJECT_ID', defaultValue: 'c5d461f849457d1fa9c1f03693707c6d'),
  });

  final EscrowV2Config config;
  final String projectId;

  Web3App? _app;
  SessionData? _session;
  AppLifecycleListener? _lifecycle;

  /// Called once a wallet has connected on the right network.
  void Function()? onConnected;

  /// Called when the wallet disconnects.
  void Function()? onDisconnected;

  /// Called when a pairing started by [startPairing] fails: the wallet rejected it, or connected on another network.
  void Function(EscrowException error)? onPairingFailed;

  @override
  bool get isConnected => _session != null && address != null;

  /// The wallet address on the configured network, or null when not connected.
  @override
  String? get address {
    final accounts = _session?.namespaces['eip155']?.accounts;
    if (accounts == null) return null;
    final prefix = '${config.caip2}:';
    for (final a in accounts) {
      if (a.startsWith(prefix)) return a.substring(prefix.length);
    }
    return null;
  }

  Future<void> _ensureApp() async {
    if (_app != null) return;
    final app = await Web3App.createInstance(
      projectId: projectId,
      metadata: const PairingMetadata(
        name: 'PLEXUS',
        description: 'PLEXUS marketplace',
        url: 'https://plexus.app',
        icons: ['https://plexus.app/icon.png'],
        // after the user approves, wallets that support it open this link to return to Plexus (AndroidManifest.xml)
        redirect: Redirect(native: 'plexus://wc'),
      ),
      logLevel: kDebugMode ? LogLevel.info : LogLevel.nothing,
    );
    if (kDebugMode) {
      // debug builds: show the relay connection in the device log (adb logcat -s flutter)
      final relay = app.core.relayClient;
      debugPrint('[WC] relay connected=${relay.isConnected}');
      relay.onRelayClientConnect.subscribe((_) => debugPrint('[WC] relay connect'));
      relay.onRelayClientDisconnect.subscribe((_) => debugPrint('[WC] relay disconnect'));
      relay.onRelayClientError.subscribe((e) => debugPrint('[WC] relay error: ${e?.error}'));
    }
    // While the wallet app is in front, Android may cut this app's network and the relay connection drops without
    // retrying. The wallet's answer waits on the relay: reconnect when the user comes back so it is delivered.
    _lifecycle ??= AppLifecycleListener(onResume: () {
      final relay = _app?.core.relayClient;
      if (relay == null || relay.isConnected) return;
      if (kDebugMode) debugPrint('[WC] app resumed, reconnecting to relay');
      relay.connect().catchError((Object e) {
        if (kDebugMode) debugPrint('[WC] reconnect failed: $e');
      });
    });
    app.onSessionDelete.subscribe((_) {
      _session = null;
      onDisconnected?.call();
    });
    _app = app;
    // Reuse a wallet that is already connected on this network (the session survives app restarts).
    for (final s in app.sessions.getAll().reversed) {
      _session = s;
      if (address != null) return;
      _session = null;
    }
  }

  /// Starts a connection and returns the WalletConnect link (shown as a QR code, or opened in a wallet app).
  /// [onConnected] fires when the user approves it in the wallet. Returns null when a wallet is already connected.
  Future<String?> startPairing() async {
    await _ensureApp();
    if (isConnected) {
      onConnected?.call();
      return null;
    }
    // Optional, not required: many wallets refuse a session that *requires* BNB Testnet
    // ("Some of the required chains are not supported yet"). When the wallet connects without
    // our chain, [address] stays null and the user gets a clear WRONG_CHAIN message below.
    final response = await _app!.connect(
      optionalNamespaces: {
        'eip155': RequiredNamespace(
          chains: [config.caip2],
          methods: const ['eth_sendTransaction', 'personal_sign'],
          events: const ['chainChanged', 'accountsChanged'],
        ),
      },
    );
    if (kDebugMode) debugPrint('[WC] pairing created, relay connected=${_app!.core.relayClient.isConnected}');
    unawaited(response.session.future.then((session) async {
      if (kDebugMode) debugPrint('[WC] session approved by ${session.peer.metadata.name}');
      _session = session;
      if (address == null) {
        // the wallet connected, but not on our network
        await disconnect();
        throw EscrowException('WRONG_CHAIN',
            'Your wallet connected to a different network. Switch it to ${config.chainName} and connect again.');
      }
      onConnected?.call();
    }).catchError((Object e) {
      if (kDebugMode) debugPrint('[WC] pairing failed: $e');
      _session = null;
      onPairingFailed?.call(e is EscrowException
          ? e
          : const EscrowException('WALLET_REJECTED', 'The wallet did not connect. Try again from the wallet app.'));
    }));
    return response.uri?.toString();
  }

  @override
  Future<String> sendTransaction({required String to, required String data, String valueHex = '0x0'}) async {
    final app = _app;
    final session = _session;
    final from = address;
    if (app == null || session == null || from == null) {
      throw const EscrowException('NOT_CONNECTED', 'Connect your wallet first.');
    }
    unawaited(_openWallet(session)); // bring the wallet app forward so the user sees the request
    try {
      final result = await app.request(
        topic: session.topic,
        chainId: config.caip2,
        request: SessionRequestParams(
          method: 'eth_sendTransaction',
          params: [
            {'from': from, 'to': to, 'data': data, 'value': valueHex},
          ],
        ),
      );
      if (result is! String || !RegExp(r'^0x[0-9a-fA-F]{64}$').hasMatch(result)) {
        throw const EscrowException('BAD_WALLET_REPLY', 'The wallet did not return a transaction. Please try again.');
      }
      return result;
    } on EscrowException {
      rethrow;
    } catch (e) {
      throw _mapWalletError(e);
    }
  }

  EscrowException _mapWalletError(Object e) {
    int? code;
    if (e is JsonRpcError) code = e.code;
    if (e is WalletConnectError) code = e.code;
    // 5000 is WalletConnect's "user rejected", 4001 is the standard wallet code for the same thing
    if (code == 5000 || code == 4001) {
      return EscrowException('USER_REJECTED', 'You rejected the request in your wallet. Nothing was paid.', cause: e);
    }
    return interpretError(e);
  }

  Future<void> _openWallet(SessionData session) async {
    final redirect = session.peer.metadata.redirect;
    final link = redirect?.native ?? redirect?.universal;
    if (link == null || link.isEmpty) return;
    try {
      await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
    } catch (_) {
      // best effort: the user can also open the wallet by hand
    }
  }

  Future<void> disconnect() async {
    final app = _app;
    final session = _session;
    _session = null;
    if (app != null && session != null) {
      try {
        await app.disconnectSession(topic: session.topic, reason: Errors.getSdkError(Errors.USER_DISCONNECTED));
      } catch (_) {}
    }
  }
}
