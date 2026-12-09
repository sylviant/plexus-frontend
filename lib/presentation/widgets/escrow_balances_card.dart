import 'dart:convert';

import 'package:plexus/core/http_auth.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:plexus/blockchain/v2/escrow_session.dart';
import 'package:plexus/blockchain/v2/escrow_v2_errors.dart';
import 'package:plexus/blockchain/v2/wallet_prompt.dart';
import 'package:plexus/core/api_config.dart';
import 'package:plexus/l10n/l10n.dart';

/// What the escrow contract holds for the connected wallet, with its three withdrawals:
/// seller earnings (withdraw, $5 minimum), buyer refunds (withdrawRefund, no minimum) and
/// referral rewards / cashback (withdrawRewards, $5 minimum and identity check). The amounts come from the contract
/// through GET /api/escrow/accounts/:wallet.
class EscrowBalancesCard extends StatefulWidget {
  const EscrowBalancesCard({super.key, this.background = const Color(0xFF1A1D27), this.textColor = const Color(0xFFEBEDF5)});

  final Color background;
  final Color textColor;

  @override
  State<EscrowBalancesCard> createState() => _EscrowBalancesCardState();
}

class _EscrowBalancesCardState extends State<EscrowBalancesCard> {
  Map<String, dynamic>? _account;
  bool _loading = false;
  String? _busy; // the withdrawal being sent

  @override
  void initState() {
    super.initState();
    if (EscrowSession.instance.isConnected) _load();
  }

  int _cents(String key) => ((_account?[key] as Map?)?['cents'] as num?)?.toInt() ?? 0;
  String _usd(int cents) => (cents / 100).toStringAsFixed(2);

  void _say(String msg, bool isError) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: isError ? Colors.red : Colors.orange),
    );
  }

  Future<void> _connect() async {
    final ok = await ensureEscrowWallet(
      context: context,
      onMessage: _say,
      connectFirstText: l10n.connecteTonWalletDAbord,
      onConnected: () { if (mounted) _load(); },
    );
    if (ok) _load();
  }

  Future<void> _load() async {
    final wallet = EscrowSession.instance.address;
    if (wallet == null) return;
    setState(() => _loading = true);
    try {
      final res = await http.get(Uri.parse('${ApiConfig.baseUrl}/escrow/accounts/$wallet')).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200 && mounted) setState(() => _account = Map<String, dynamic>.from(json.decode(res.body) as Map));
    } catch (e) {
      debugPrint('escrow balances: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _withdraw(String kind) async {
    if (!await ensureEscrowWallet(context: context, onMessage: _say, connectFirstText: l10n.connecteTonWalletDAbord)) return;
    setState(() => _busy = kind);
    try {
      final s = EscrowSession.instance.service;
      switch (kind) {
        case 'balance':
          await s.withdraw();
          break;
        case 'refund':
          await s.withdrawRefund();
          break;
        case 'rewards':
          await s.withdrawRewards();
          break;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.escrowWithdrawSent), backgroundColor: Colors.green),
      );
      await _load();
    } on EscrowException catch (e) {
      _say(e.message, true);
    } catch (e) {
      _say(interpretError(e).message, true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final connected = EscrowSession.instance.isConnected;
    final sub = widget.textColor.withValues(alpha: 0.6);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: widget.background, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.lock_outline_rounded, size: 16, color: widget.textColor),
            const SizedBox(width: 8),
            Expanded(
              child: Text(l10n.escrowBalancesTitle,
                  style: TextStyle(color: widget.textColor, fontWeight: FontWeight.w700, fontSize: 14)),
            ),
            if (connected)
              IconButton(
                onPressed: _loading ? null : _load,
                icon: Icon(Icons.refresh_rounded, size: 18, color: sub),
                visualDensity: VisualDensity.compact,
              ),
          ]),
          const SizedBox(height: 8),
          if (!connected) ...[
            Text(l10n.escrowConnectToSee, style: TextStyle(color: sub, fontSize: 12)),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _connect,
              icon: const Icon(Icons.link_rounded, size: 16),
              label: Text(l10n.escrowConnectWallet),
            ),
          ] else if (_account == null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: _loading
                  ? const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                  : _walletRow(sub),
            )
          else ...[
            _walletRow(sub),
            const SizedBox(height: 8),
            _row(l10n.escrowSalesEarnings, 'balance', _cents('balance') >= _cents('minWithdrawal') && _cents('balance') > 0),
            _row(l10n.escrowRefunds, 'refund', _cents('refund') > 0),
            _row(l10n.escrowRewards, 'rewards',
                _account!['verified'] == true && _cents('rewards') >= _cents('minWithdrawal') && _cents('rewards') > 0),
            const SizedBox(height: 6),
            Text(l10n.escrowMinimumNote(_usd(_cents('minWithdrawal'))), style: TextStyle(color: sub, fontSize: 11)),
            if (_account!['verified'] != true && _cents('rewards') > 0)
              Text(l10n.escrowRewardsNeedVerification, style: const TextStyle(color: Colors.orange, fontSize: 11)),
          ],
        ],
      ),
    );
  }

  /// The connected wallet's address, with a button to disconnect it (the next connect can pick another wallet).
  Widget _walletRow(Color sub) {
    return Row(children: [
      Expanded(
        child: Text(EscrowSession.instance.address ?? '',
            style: TextStyle(color: sub, fontSize: 11), overflow: TextOverflow.ellipsis),
      ),
      TextButton.icon(
        onPressed: _busy == null ? _disconnect : null,
        icon: const Icon(Icons.link_off_rounded, size: 16),
        label: Text(l10n.deconnecter, style: const TextStyle(fontSize: 12)),
        style: TextButton.styleFrom(foregroundColor: Colors.redAccent, visualDensity: VisualDensity.compact),
      ),
    ]);
  }

  Future<void> _disconnect() async {
    await EscrowSession.instance.disconnect();
    if (mounted) setState(() => _account = null);
  }

  Widget _row(String label, String kind, bool canWithdraw) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(child: Text(label, style: TextStyle(color: widget.textColor, fontSize: 13))),
        Text('${_usd(_cents(kind))} USDT', style: TextStyle(color: widget.textColor, fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(width: 10),
        SizedBox(
          height: 30,
          child: ElevatedButton(
            onPressed: canWithdraw && _busy == null ? () => _withdraw(kind) : null,
            style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12)),
            child: _busy == kind
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(l10n.retirer, style: const TextStyle(fontSize: 12)),
          ),
        ),
      ]),
    );
  }
}
