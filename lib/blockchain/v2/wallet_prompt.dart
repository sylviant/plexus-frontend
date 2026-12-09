import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:url_launcher/url_launcher.dart';

import 'escrow_session.dart';
import 'escrow_v2_errors.dart';

/// True when a wallet is connected. Otherwise starts the connection (browser wallet on web, or the wallet app through
/// WalletConnect) and returns false: the user presses the button again once the wallet is connected.
/// [onMessage] shows an error (isError true) or the "connect first" hint (isError false).
Future<bool> ensureEscrowWallet({
  required void Function(String message, bool isError) onMessage,
  required String connectFirstText,
  void Function()? onConnected,
}) async {
  final session = EscrowSession.instance;
  if (session.isConnected) return true;
  try {
    if (kIsWeb && session.browserWalletAvailable) {
      await session.connectBrowserWallet();
      onConnected?.call();
      return true;
    }
    final uri = await session.startWalletConnect(onConnected: onConnected ?? () {});
    if (uri == null) return session.isConnected;
    await launchUrl(Uri.parse(uri), mode: LaunchMode.externalApplication);
  } on EscrowException catch (e) {
    onMessage(e.message, true);
    return false;
  } catch (e) {
    onMessage(interpretError(e).message, true);
    return false;
  }
  onMessage(connectFirstText, false);
  return false;
}
