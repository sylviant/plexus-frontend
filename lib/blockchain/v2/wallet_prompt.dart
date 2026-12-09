import 'package:flutter/foundation.dart' show debugPrint, defaultTargetPlatform, kDebugMode, kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'escrow_session.dart';
import 'escrow_v2_errors.dart';

/// True when a wallet is connected. Otherwise starts the connection (browser wallet on web, or a wallet app through
/// WalletConnect) and returns false: the user presses the button again once the wallet is connected.
/// [onMessage] shows an error (isError true) or the "connect first" hint (isError false).
Future<bool> ensureEscrowWallet({
  required BuildContext context,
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
    final uri = await session.startWalletConnect(
      onConnected: onConnected ?? () {},
      onFailed: (e) => onMessage(e.message, true), // wrong network or rejected: say so instead of waiting forever
    );
    if (uri == null) return session.isConnected;
    if (!context.mounted) return false;
    await openWalletConnectLink(context, uri);
  } on EscrowException catch (e) {
    onMessage(e.message, true);
    return false;
  } catch (e, st) {
    if (kDebugMode) debugPrint('[WC] connect failed: $e\n$st');
    onMessage(interpretError(e).message, true);
    return false;
  }
  onMessage(connectFirstText, false);
  return false;
}

/// A wallet app that can take a WalletConnect request through its own link.
class WalletApp {
  const WalletApp(this.name, this.linkPrefix, this.icon);
  final String name;

  /// Followed by the encoded `wc:` request.
  final String linkPrefix;
  final String icon;

  Uri linkFor(String wcUri) => Uri.parse('$linkPrefix${Uri.encodeComponent(wcUri)}');
}

/// Known wallets. Each opens the request straight on its approval screen (MetaMask opens a bare `wc:` link to its
/// home screen without showing the request). Android finds them through the <queries> in AndroidManifest.xml.
const knownWallets = <WalletApp>[
  WalletApp('MetaMask', 'metamask://wc?uri=', 'assets/wallets/metamask.png'),
  WalletApp('Trust Wallet', 'trust://wc?uri=', 'assets/wallets/trust.png'),
  WalletApp('Binance Web3', 'bnc://app.binance.com/cedefi/wc?uri=', 'assets/wallets/binance.png'),
  WalletApp('Coinbase Wallet', 'cbwallet://wc?uri=', 'assets/wallets/coinbase.png'),
  WalletApp('Rainbow', 'rainbow://wc?uri=', 'assets/wallets/rainbow.png'),
  WalletApp('SafePal', 'safepal://wc?uri=', 'assets/wallets/safepal.png'),
  WalletApp('OKX Wallet', 'okex://main/wc?uri=', 'assets/wallets/okx.png'),
  WalletApp('Crypto.com', 'cryptowallet://wc?uri=', 'assets/wallets/cryptocom.png'),
];

/// The known wallets installed on this phone.
Future<List<WalletApp>> installedWallets(String wcUri) async {
  final found = <WalletApp>[];
  for (final w in knownWallets) {
    try {
      if (await canLaunchUrl(w.linkFor(wcUri))) found.add(w);
    } catch (_) {}
  }
  return found;
}

/// Sends the WalletConnect request [wcUri] to a wallet.
/// Android: Android's own "Open with" panel, listing every installed app that takes WalletConnect links.
/// iPhone: the installed known wallets (one opens directly, several give a choice).
/// Web or desktop, or when no wallet can open it: a QR code to scan.
Future<void> openWalletConnectLink(BuildContext context, String wcUri) async {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    if (await _androidOpenWith(wcUri)) return;
  } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    final wallets = await installedWallets(wcUri);
    if (!context.mounted) return;
    if (wallets.length == 1 && await _launch(wallets.single.linkFor(wcUri))) return;
    if (wallets.length > 1) {
      final choice = await _chooseWallet(context, wallets);
      if (choice == null) return; // closed: the user can press connect again
      final link = choice == _otherWallet ? Uri.parse(wcUri) : choice.linkFor(wcUri);
      if (await _launch(link)) return;
    } else if (await _launch(Uri.parse(wcUri))) {
      return;
    }
  }
  if (context.mounted) await _showQr(context, wcUri);
}

const _openWith = MethodChannel('plexus/open_with'); // MainActivity.kt

/// True when Android showed its "Open with" panel; false when no installed app can open the link.
Future<bool> _androidOpenWith(String wcUri) async {
  try {
    return await _openWith.invokeMethod<bool>('openWith', {'uri': wcUri, 'title': 'Open with'}) ?? false;
  } catch (_) {
    return _launch(Uri.parse(wcUri)); // older build without the panel: let Android pick the default wallet
  }
}

const _otherWallet = WalletApp('Other wallet', '', '');

Future<bool> _launch(Uri link) async {
  try {
    return await launchUrl(link, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

Future<WalletApp?> _chooseWallet(BuildContext context, List<WalletApp> wallets) {
  return showModalBottomSheet<WalletApp>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Choose your wallet', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
          for (final w in wallets)
            ListTile(
              leading: Image.asset(w.icon, width: 32, height: 32,
                  errorBuilder: (_, __, ___) => const Icon(Icons.account_balance_wallet_outlined)),
              title: Text(w.name),
              onTap: () => Navigator.pop(ctx, w),
            ),
          ListTile(
            leading: const Icon(Icons.more_horiz),
            title: const Text('Other wallet'),
            subtitle: const Text('Any other WalletConnect wallet on this phone'),
            onTap: () => Navigator.pop(ctx, _otherWallet),
          ),
        ],
      ),
    ),
  );
}

Future<void> _showQr(BuildContext context, String wcUri) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Scan with your wallet', textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            SizedBox(width: 200, height: 200, child: QrImageView(data: wcUri, size: 200)),
            const SizedBox(height: 12),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ],
        ),
      ),
    ),
  );
}
