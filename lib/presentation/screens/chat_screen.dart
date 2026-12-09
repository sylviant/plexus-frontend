import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:plexus/core/providers/auth_provider.dart';
import 'package:plexus/core/providers/socket_provider.dart';
import 'package:provider/provider.dart';
import 'package:plexus/core/http_auth.dart' as http;
import 'package:plexus/core/api_config.dart';
import 'package:go_router/go_router.dart';
import 'package:plexus/l10n/l10n.dart';
import 'package:plexus/blockchain/v2/escrow_session.dart';
import 'package:plexus/blockchain/v2/escrow_v2_errors.dart';
import 'package:plexus/blockchain/v2/escrow_v2_models.dart';
import 'package:plexus/blockchain/v2/wallet_prompt.dart';

class ChatScreen extends StatefulWidget {
  final String conversationId;
  final String? otherName;
  final String? productTitle;
  final String? orderId;

  const ChatScreen({
    required this.conversationId,
    this.otherName,
    this.productTitle,
    this.orderId,
    super.key,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final List<ChatMessage> _messages = <ChatMessage>[];
  late SocketProvider _socketProvider;
  StreamSubscription? _messageSubscription;

  Map<String, dynamic>? _currentOrder;
  OrderInfo? _chainOrder; // the escrow order as the contract stores it (delivery fee change waiting, ...)
  bool _isRefreshing = false;

  // ─── Palette ─────────────────────────────────────────────────────────────
  static const Color _primary    = Color(0xFF1A237E);
  static const Color _primaryMid = Color(0xFF3949AB);
  static const Color _surface    = Color(0xFFF4F6FB);
  static const Color _border     = Color(0xFFE2E8F0);
  static const Color _textMain   = Color(0xFF0F172A);
  static const Color _textSub    = Color(0xFF64748B);

  @override
  void initState() {
    super.initState();
    _socketProvider =
        Provider.of<SocketProvider>(context, listen: false);
    _socketProvider.enterChat(widget.conversationId);
    _loadHistory();
    _listenToStream();
    _refreshOrder();
  }

  // ─── Backend logic (unchanged) ───────────────────────────────────────────

  Future<void> _refreshOrder() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);

    try {
      String? idToFetch = (widget.orderId != null && widget.orderId!.isNotEmpty)
          ? widget.orderId
          : null;

      // Si orderId non fourni, on interroge le backend via le conversationId
      if (idToFetch == null) {
        final res = await http
            .get(Uri.parse(
            '${ApiConfig.baseUrl}/orders/conversation/${widget.conversationId}'))
            .timeout(const Duration(seconds: 8));

        if (res.statusCode == 200) {
          final dynamic decoded = json.decode(res.body);
          if (decoded != null) {
            // La route peut retourner un objet direct ou un tableau
            if (decoded is List && decoded.isNotEmpty) {
              idToFetch = decoded.first['_id'];
            } else if (decoded is Map<String, dynamic>) {
              idToFetch = decoded['_id'];
            }
          }
        }
      }

      // Une fois l'ID connu, on charge les détails complets de la commande
      if (idToFetch != null && idToFetch.isNotEmpty) {
        final res = await http
            .get(Uri.parse('${ApiConfig.baseUrl}/orders/$idToFetch'))
            .timeout(const Duration(seconds: 8));

        if (res.statusCode == 200) {
          final order = json.decode(res.body);
          if (mounted) {
            setState(() => _currentOrder = order);
          }
          if (order is Map && order['escrowId'] != null) _loadChainOrder(idToFetch);
        }
      }
    } catch (e) {
      debugPrint("Erreur refresh: $e");
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  // ── Escrow V2: the money of a paid order moves only through the contract ──
  bool get _isEscrowOrder => _currentOrder?['escrowId'] != null;

  void _snack(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), backgroundColor: color));
  }

  /// True when a wallet is connected. Otherwise starts the connection and returns false (see ensureEscrowWallet).
  Future<bool> _ensureWallet() => ensureEscrowWallet(
        context: context,
        onMessage: (m, isError) => _snack(m, isError ? Colors.red : Colors.orange),
        connectFirstText: l10n.connecteTonWalletDAbord,
      );

  Future<void> _loadChainOrder(String orderId) async {
    try {
      final o = await EscrowSession.instance.onchainOrder(orderId);
      if (mounted) setState(() => _chainOrder = o);
    } catch (e) {
      debugPrint('on-chain order: $e');
    }
  }

  String _orderRef() => EscrowSession.orderRefFor((_currentOrder?['_id'] ?? widget.orderId).toString());
  static String _usdt(BigInt wei) => ((wei ~/ BigInt.from(10).pow(16)).toInt() / 100).toStringAsFixed(2);

  /// Sends one wallet transaction on this order, then refreshes. The status follows the contract events.
  Future<void> _sendEscrowTx(Future<String> Function() send) async {
    if (!await _ensureWallet()) return;
    try {
      await send();
      _snack(l10n.transactionSent, Colors.green);
      _refreshOrder();
    } on EscrowException catch (e) {
      _snack(e.message, Colors.red);
    } catch (e) {
      _snack(interpretError(e).message, Colors.red);
    }
  }

  // Seller: change the delivery fee once before shipping (proposeDeliveryAdjustment).
  Future<void> _proposeDeliveryFee() async {
    final amountCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final current = _chainOrder != null ? _usdt(_chainOrder!.deliveryAmount) : null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.deliveryFeeChange),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l10n.deliveryFeeChangeHelp, style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 12),
          TextField(
            controller: amountCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: l10n.newDeliveryFeeUsdt, hintText: current),
          ),
          TextField(controller: reasonCtrl, decoration: InputDecoration(labelText: l10n.reasonLabel)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.annuler)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.sendLabel)),
        ],
      ),
    );
    if (ok != true) return;
    final value = double.tryParse(amountCtrl.text.trim().replaceAll(',', '.'));
    if (value == null || value < 0) {
      _snack(l10n.newDeliveryFeeUsdt, Colors.red);
      return;
    }
    final wei = BigInt.from((value * 100).round()) * BigInt.from(10).pow(16);
    await _sendEscrowTx(() => EscrowSession.instance.service.proposeDeliveryAdjustment(_orderRef(), wei, reasonCtrl.text.trim()));
  }

  // Seller: cancel before shipping, the buyer is refunded in full (cancelBySeller).
  Future<void> _cancelBySeller() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(l10n.cancelOrderConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.annuler)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.cancelOrderRefund)),
        ],
      ),
    );
    if (ok == true) await _sendEscrowTx(() => EscrowSession.instance.service.cancelBySeller(_orderRef()));
  }

  // ── Returns approved by PLEXUS on a dispute (contract status ReturnApproved / ReturnShipped) ──
  int? get _returnStep {
    final st = _isEscrowOrder ? _chainOrder?.status : null;
    return st == OrderInfo.returnApproved || st == OrderInfo.returnShipped ? st : null;
  }

  static String _date(int unixSeconds) {
    final d = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<bool> _confirmDialog(String title, String text, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.annuler)),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
          ],
        ),
      ) ==
      true;

  // Seller: fund the return postage (escrow earnings first, then the wallet).
  Future<void> _fundReturnPostage() async {
    final o = _chainOrder;
    if (o == null) return;
    final label = l10n.returnPayPostage(_usdt(o.returnCost));
    if (!await _confirmDialog(label, l10n.returnPayPostageHelp, l10n.sendLabel)) return;
    await _sendEscrowTx(() => EscrowSession.instance.service.fundReturnPostageForOrder(_orderRef()));
  }

  // Buyer: record the return shipment.
  Future<void> _shipReturn() async {
    final trackingC = TextEditingController();
    String carrier = _carriers.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(l10n.returnShipItem),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l10n.returnShipHelp, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: carrier,
              isExpanded: true,
              decoration: InputDecoration(labelText: l10n.transporteur),
              items: _carriers.map((c) => DropdownMenuItem(value: c, child: Text(trData(c)))).toList(),
              onChanged: (v) => setD(() => carrier = v ?? carrier),
            ),
            TextField(controller: trackingC, decoration: InputDecoration(labelText: l10n.trackingNumberRequired)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.annuler)),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.sendLabel)),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _sendEscrowTx(() => EscrowSession.instance.service.markReturnShipped(_orderRef(), carrier: carrier, tracking: trackingC.text));
  }

  // Seller: the item came back, the contract refunds the buyer.
  Future<void> _confirmReturnReceived() async {
    if (!await _confirmDialog(l10n.returnItemReceived, l10n.returnConfirmHelp, l10n.returnItemReceived)) return;
    await _sendEscrowTx(() => EscrowSession.instance.service.confirmReturnReceived(_orderRef()));
  }

  // Seller: the returned item is not right, the dispute goes back to PLEXUS.
  Future<void> _contestReturn() async {
    final reasonC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.returnContest),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(l10n.returnContestHelp, style: const TextStyle(fontSize: 12)),
          TextField(controller: reasonC, maxLines: 3, decoration: InputDecoration(labelText: l10n.reasonLabel)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.annuler)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.sendLabel)),
        ],
      ),
    );
    if (ok != true || reasonC.text.trim().isEmpty) return;
    await _sendEscrowTx(() => EscrowSession.instance.service.contestReturn(_orderRef(), reasonC.text.trim()));
  }

  Widget _waiting(String label) => _ActionButton(label: label, icon: Icons.hourglass_top_rounded, color: const Color(0xFF94A3B8));

  Widget _sellerReturnButtons(int step) {
    final o = _chainOrder!;
    if (step == OrderInfo.returnApproved) {
      if (!o.returnFunded && o.returnCost > BigInt.zero) {
        return _ActionButton(
          label: l10n.returnPayPostage(_usdt(o.returnCost)),
          icon: Icons.payments_outlined,
          color: const Color(0xFFF59E0B),
          onPressed: _fundReturnPostage,
        );
      }
      return _waiting(l10n.returnWaitingBuyer);
    }
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _ActionButton(
        label: l10n.returnItemReceived,
        icon: Icons.inventory_2_outlined,
        color: const Color(0xFF10B981),
        onPressed: _confirmReturnReceived,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: l10n.returnContest,
        icon: Icons.gavel_rounded,
        color: const Color(0xFFEF4444),
        onPressed: _contestReturn,
      ),
    ]);
  }

  Widget _buyerReturnButtons(int step) {
    final o = _chainOrder!;
    if (step == OrderInfo.returnApproved) {
      if (!o.returnFunded) return _waiting(l10n.returnWaitingPostage);
      return _ActionButton(
        label: l10n.returnShipItem,
        icon: Icons.assignment_return_outlined,
        color: const Color(0xFF3B82F6),
        onPressed: _shipReturn,
      );
    }
    return _waiting(l10n.returnWaitingSeller);
  }

  // Buyer: answer the seller's higher delivery fee (accept pays the difference, decline refunds everything).
  Future<void> _answerDeliveryFee() async {
    final o = _chainOrder;
    if (o == null) return;
    final accept = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.deliveryFeeChange),
        content: Text(l10n.deliveryFeeProposal(_usdt(o.deliveryAmount), _usdt(o.proposedDelivery))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.annuler)),
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.declineRefundLabel)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.acceptLabel)),
        ],
      ),
    );
    if (accept == null) return;
    await _sendEscrowTx(() => accept
        ? EscrowSession.instance.service.acceptDeliveryAdjustmentForOrder(_orderRef())
        : EscrowSession.instance.service.declineDeliveryAdjustment(_orderRef()));
  }

  Future<void> _confirmReceipt() async {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final orderId = _currentOrder?['_id'] ?? widget.orderId;
    if (orderId == null) return;

    if (_isEscrowOrder) {
      // The buyer's wallet confirms on the contract, which pays the seller. The status follows the blockchain.
      if (!await _ensureWallet()) return;
      try {
        await EscrowSession.instance.service.confirmReceipt(EscrowSession.orderRefFor(orderId.toString()));
        final systemMsg = ChatMessage(
          text: "📢 SYSTÈME : Réception confirmée. Fonds libérés.",
          user: ChatUser(id: 'system', firstName: 'PLEXUS'),
          createdAt: DateTime.now(),
        );
        _socketProvider.sendMessage(systemMsg, widget.conversationId, 'Système');
        _snack(l10n.merciLeVendeurAEte, Colors.green);
        _refreshOrder();
      } on EscrowException catch (e) {
        _snack(e.message, Colors.red);
      } catch (e) {
        _snack(interpretError(e).message, Colors.red);
      }
      return;
    }

    try {
      final res = await http.put(
        Uri.parse('${ApiConfig.baseUrl}/orders/$orderId/receive'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'senderName': auth.currentUser?.firstName ?? l10n.acheteur
        }),
      );

      if (res.statusCode == 200) {
        final systemMsg = ChatMessage(
          text: "📢 SYSTÈME : Réception confirmée. Fonds libérés.",
          user: ChatUser(id: 'system', firstName: 'PLEXUS'),
          createdAt: DateTime.now(),
        );
        _socketProvider.sendMessage(
            systemMsg, widget.conversationId, 'Système');
        _refreshOrder();
      }
    } catch (e) {
      debugPrint("Erreur réception: $e");
    }
  }

  Future<void> _updateStatus(String newStatus, String msgText,
      {double? shippingFee}) async {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final orderId = _currentOrder?['_id'] ?? widget.orderId;
    if (orderId == null) return;

    try {
      final Map<String, dynamic> body = {
        'status': newStatus,
        'senderName':
        auth.currentUser?.firstName ?? l10n.utilisateurPlexus,
      };
      if (shippingFee != null) body['shippingFee'] = shippingFee;

      final res = await http.put(
        Uri.parse('${ApiConfig.baseUrl}/orders/$orderId/status'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode(body),
      );

      if (res.statusCode == 200) {
        final systemMsg = ChatMessage(
          text: "📢 SYSTÈME : $msgText",
          user: ChatUser(id: 'system', firstName: 'PLEXUS'),
          createdAt: DateTime.now(),
        );
        _socketProvider.sendMessage(
            systemMsg, widget.conversationId, 'Système');
        final updatedData = json.decode(res.body);
        setState(() {
          _messages.insert(0, systemMsg);
          _currentOrder = updatedData;
        });
      }
    } catch (e) {
      debugPrint("Erreur statut: $e");
    }
  }

  // NOUVEAU — remplace l'ancien _showShippingForm : les frais de livraison
  // sont déjà inclus dans le paiement initial (voir computeShippingFee côté
  // backend), donc le vendeur n'a plus qu'à indiquer transporteur + suivi.
  static const List<String> _carriers = [
    'Bufalo Express', 'General Express', 'Guichet Express', 'DHL',
    'UPS', 'FedEx', 'Chronopost', 'La Poste', 'Main propre', 'Autre',
  ];

  Future<void> _markAsShipped() async {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final orderId = _currentOrder?['_id'] ?? widget.orderId;
    if (orderId == null) return;

    final trackingC = TextEditingController();
    String selectedCarrier = _carriers.first;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              Icon(Icons.local_shipping_outlined,
                  color: _primary, size: 20),
              SizedBox(width: 10),
              Text(
                l10n.expedierLeColis,
                style: TextStyle(
                    color: _primary,
                    fontWeight: FontWeight.w800,
                    fontSize: 16),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.transporteur,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: _textSub)),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  initialValue: selectedCarrier,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    contentPadding:
                    EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  items: _carriers
                      .map((c) => DropdownMenuItem(value: c, child: Text(trData(c))))
                      .toList(),
                  onChanged: (value) => setDialogState(
                          () => selectedCarrier = value ?? selectedCarrier),
                ),
                const SizedBox(height: 12),
                _dialogField(
                    controller: trackingC,
                    label: l10n.nSuiviOptionnel,
                    icon: Icons.qr_code_outlined),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.annuler,
                  style: TextStyle(color: _textSub)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: _primary,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                elevation: 0,
              ),
              child: Text(l10n.confirmerLExpedition,
                  style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;

    try {
      final res = await http.put(
        Uri.parse('${ApiConfig.baseUrl}/orders/$orderId/ship'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'trackingNumber': trackingC.text,
          'shippingCarrier': selectedCarrier,
        }),
      );

      if (res.statusCode == 200 && _isEscrowOrder) {
        // The server kept the tracking details; the seller's wallet now confirms the shipment on the contract,
        // which starts the release timer. The order shows "shipped" once the contract's event is confirmed.
        if (trackingC.text.trim().isEmpty) {
          _snack(l10n.nSuiviOptionnel, Colors.orange);
          return;
        }
        if (!await _ensureWallet()) return;
        try {
          // a little in the past: the contract refuses a shipping time ahead of its own clock
          final shippedAt = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000 - 120;
          await EscrowSession.instance.service.markShipped(EscrowSession.orderRefFor(orderId.toString()),
              carrier: selectedCarrier, tracking: trackingC.text.trim(), shippedAt: shippedAt);
        } on EscrowException catch (e) {
          _snack(e.message, Colors.red);
          return;
        } catch (e) {
          _snack(interpretError(e).message, Colors.red);
          return;
        }
      }

      if (res.statusCode == 200) {
        String msg = "📦 *COLIS EXPÉDIÉ* :\n• Transporteur: $selectedCarrier";
        if (trackingC.text.isNotEmpty) msg += "\n• Suivi: ${trackingC.text}";
        final systemMsg = ChatMessage(
          text: "📢 SYSTÈME : $msg",
          user: ChatUser(id: 'system', firstName: 'PLEXUS'),
          createdAt: DateTime.now(),
        );
        _socketProvider.sendMessage(
            systemMsg, widget.conversationId, 'Système');
        final updatedData = json.decode(res.body);
        setState(() {
          _messages.insert(0, systemMsg);
          _currentOrder = updatedData;
        });
      }
    } catch (e) {
      debugPrint("Erreur expédition: $e");
    }
  }

  Widget _dialogField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    TextInputType? keyboardType,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      style: const TextStyle(color: _textMain, fontSize: 14),
      decoration: InputDecoration(
        labelText: label,
        labelStyle:
        const TextStyle(color: _textSub, fontSize: 13),
        prefixIcon: Icon(icon, color: _textSub, size: 18),
        filled: true,
        fillColor: _surface,
        contentPadding: const EdgeInsets.symmetric(
            horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide:
          const BorderSide(color: _border, width: 1.5),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide:
          const BorderSide(color: _border, width: 1.5),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide:
          const BorderSide(color: _primaryMid, width: 2),
        ),
      ),
    );
  }

  Future<void> _loadHistory() async {
    try {
      final response = await http.get(Uri.parse(
          '${ApiConfig.baseUrl}/messages/${widget.conversationId}'));
      if (response.statusCode == 200) {
        final List<dynamic> data = json.decode(response.body);
        if (mounted) {
          setState(() {
            _messages.clear();
            _messages.addAll(data
                .map((m) => ChatMessage(
              text: m['text'],
              user: ChatUser(
                  id: m['senderId'],
                  firstName: m['senderName']),
              createdAt: DateTime.parse(m['createdAt']),
            ))
                .toList()
                .reversed);
          });
        }
      }
    } catch (e) {
      debugPrint("Erreur history: $e");
    }
  }

  void _listenToStream() {
    _messageSubscription =
        _socketProvider.messageStream.listen((message) {
          if (mounted) {
            setState(() => _messages.insert(0, message));
            if (message.text.contains("SYSTÈME") ||
                message.text.contains("COLIS EXPÉDIÉ")) {
              _refreshOrder();
            }
          }
        });
  }

  @override
  void dispose() {
    _messageSubscription?.cancel();
    _socketProvider.leaveChat();
    super.dispose();
  }

  // ─── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final currentUser =
        Provider.of<AuthProvider>(context).currentUser;
    if (currentUser == null) {
      return const Scaffold(
          body: Center(child: CircularProgressIndicator()));
    }

    return Scaffold(
      backgroundColor: _surface,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 1,
        shadowColor: _primary.withValues(alpha: 0.08),
        leading: IconButton(
          icon: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _border, width: 1.2),
            ),
            child: const Icon(Icons.arrow_back_ios_new_rounded,
                size: 15, color: _textMain),
          ),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Row(
          children: [
            // Avatar
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [_primary, _primaryMid],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Text(
                  (widget.otherName ?? 'P')
                      .substring(0, 1)
                      .toUpperCase(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.otherName ?? l10n.journalDeTransaction,
                    style: const TextStyle(
                      color: _textMain,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (widget.productTitle != null)
                    Text(
                      widget.productTitle!,
                      style: const TextStyle(
                          color: _textSub, fontSize: 10),
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: IconButton(
              icon: _isRefreshing
                  ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: _primary),
              )
                  : Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: _surface,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                      color: _border, width: 1.2),
                ),
                child: const Icon(Icons.refresh_rounded,
                    size: 16, color: _textMain),
              ),
              onPressed: _refreshOrder,
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_currentOrder != null)
            _buildActionPanel(currentUser),
          Expanded(
            child: DashChat(
              currentUser: currentUser,
              onSend: (ChatMessage m) {},
              messages: _messages.map(_localizedMessage).toList(),
              inputOptions: const InputOptions(
                sendOnEnter: false,
                inputDisabled: true,
              ),
              messageOptions: MessageOptions(
                currentUserContainerColor: _primary,
                containerColor: Colors.white,
                showOtherUsersAvatar: true,
                messagePadding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 10),
                borderRadius: 16,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Affichage : traduit les messages système (stockés en français) selon la langue du téléphone.
  ChatMessage _localizedMessage(ChatMessage m) {
    final String t = trChatText(m.text);
    if (t == m.text) return m;
    return ChatMessage(
      text: t,
      user: m.user,
      createdAt: m.createdAt,
      medias: m.medias,
      customProperties: m.customProperties,
    );
  }

  // ─── Action panel ─────────────────────────────────────────────────────────

  Widget _buildActionPanel(ChatUser currentUser) {
    final bool isSeller =
        _currentOrder!['sellerId'] == currentUser.id;
    final String status = _currentOrder!['status'] ?? '';

    // Status color
    Color statusColor;
    IconData statusIcon;
    switch (status) {
      case 'PENDING_SHIPPING':
        statusColor = const Color(0xFFF59E0B);
        statusIcon = Icons.hourglass_top_rounded;
        break;
      case 'PAID':
        statusColor = const Color(0xFF10B981);
        statusIcon = Icons.payments_outlined;
        break;
      case 'SHIPPED':
        statusColor = const Color(0xFF3B82F6);
        statusIcon = Icons.local_shipping_outlined;
        break;
      case 'DELIVERED_BY_SELLER':
        statusColor = const Color(0xFF8B5CF6);
        statusIcon = Icons.inventory_2_outlined;
        break;
      case 'WAITING_BUYER_CONFIRMATION':
        statusColor = const Color(0xFFF59E0B);
        statusIcon = Icons.pending_actions_outlined;
        break;
      case 'COMPLETED':
        statusColor = const Color(0xFF10B981);
        statusIcon = Icons.check_circle_outline_rounded;
        break;
      default:
        statusColor = _textSub;
        statusIcon = Icons.info_outline_rounded;
    }

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(
          bottom: BorderSide(color: _border, width: 1),
        ),
        boxShadow: [
          BoxShadow(
            color: _primary.withValues(alpha: 0.05),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding:
      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Status badge row
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                      color: statusColor.withValues(alpha: 0.25),
                      width: 1),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(statusIcon, size: 12, color: statusColor),
                    const SizedBox(width: 5),
                    Text(
                      status.replaceAll('_', ' '),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: statusColor,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ],
                ),
              ),

              // Referral discount badge
              if (!isSeller &&
                  _currentOrder!['discountAmount'] != null &&
                  (_currentOrder!['discountAmount'] as num) > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: const Color(0xFF10B981)
                            .withValues(alpha: 0.25),
                        width: 1),
                  ),
                  child: Text(
                    '🎁 -${(_currentOrder!['discountAmount'] as num).toStringAsFixed(2)}\$',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF10B981),
                    ),
                  ),
                ),
              ],

              const Spacer(),

              // Action buttons
              if (isSeller) _buildSellerButtons(status),
              if (!isSeller) _buildBuyerButtons(status),
            ],
          ),
          if (_returnStep != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: isSeller ? _sellerReturnButtons(_returnStep!) : _buyerReturnButtons(_returnStep!),
              ),
            ),
          if (_returnStep != null && _chainOrder!.returnDeadline > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                l10n.returnNextStepBefore(_date(_chainOrder!.returnDeadline)),
                style: TextStyle(fontSize: 11, color: _textSub),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSellerButtons(String status) {
    if (_returnStep != null) return const SizedBox.shrink(); // shown on their own line (_buildActionPanel)
    // NOUVEAU — le frais de livraison est déjà payé à la commande
    // (voir computeShippingFee), donc PENDING_SHIPPING et PAID mènent
    // tous deux directement à l'expédition : plus d'étape "offre" séparée.
    if (_isEscrowOrder && status == "PENDING_SHIPPING") {
      // Contract: a delivery fee change waiting for the buyer blocks shipping until the buyer answers.
      if (_chainOrder?.status == OrderInfo.adjustmentProposed) {
        return _ActionButton(label: l10n.deliveryFeeWaitingBuyer, icon: Icons.hourglass_top_rounded, color: const Color(0xFF94A3B8));
      }
      return Row(mainAxisSize: MainAxisSize.min, children: [
        _ActionButton(
          label: l10n.marquerExpedie,
          icon: Icons.send_rounded,
          color: const Color(0xFFF59E0B),
          onPressed: _markAsShipped,
        ),
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_vert_rounded, size: 20),
          onSelected: (v) => v == 'fee' ? _proposeDeliveryFee() : _cancelBySeller(),
          itemBuilder: (_) => [
            PopupMenuItem(value: 'fee', child: Text(l10n.deliveryFeeChange)),
            PopupMenuItem(value: 'cancel', child: Text(l10n.cancelOrderRefund)),
          ],
        ),
      ]);
    }
    if (status == "PENDING_SHIPPING" || status == "PAID") {
      return _ActionButton(
        label: l10n.marquerExpedie,
        icon: Icons.send_rounded,
        color: const Color(0xFFF59E0B),
        onPressed: _markAsShipped,
      );
    }
    if (status == "SHIPPED") {
      return _ActionButton(
        label: l10n.marquerLivre,
        icon: Icons.inventory_2_outlined,
        color: const Color(0xFF64748B),
        onPressed: () => _updateStatus("DELIVERED_BY_SELLER",
            "Vendeur confirme la livraison. Attente acheteur."),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildBuyerButtons(String status) {
    if (_returnStep != null) return const SizedBox.shrink(); // shown on their own line (_buildActionPanel)
    if (_isEscrowOrder && status == "PENDING_SHIPPING" && _chainOrder?.status == OrderInfo.adjustmentProposed) {
      return _ActionButton(
        label: l10n.deliveryFeeChange,
        icon: Icons.local_shipping_outlined,
        color: const Color(0xFFF59E0B),
        onPressed: _answerDeliveryFee,
      );
    }
    // LEGACY — plus jamais atteint par de nouvelles commandes (le frais est
    // maintenant payé dès la commande initiale). Conservé uniquement pour
    // que d'éventuelles commandes déjà bloquées dans cet état puissent
    // encore être finalisées par l'acheteur.
    if (status == "WAITING_BUYER_CONFIRMATION") {
      final dynamic rawFee = _currentOrder?['shippingFee'] ??
          _currentOrder?['shipping_fee'] ??
          _currentOrder?['fee'];
      final double fee = (rawFee != null)
          ? double.tryParse(rawFee.toString()) ?? 0.0
          : 0.0;
      // The buyer pays the delivery fee only: the 2% commission is taken from the seller by the contract.
      final bool isPriceLoaded = fee > 0 ||
          (rawFee != null && rawFee.toString() == "0");

      return _ActionButton(
        label: !isPriceLoaded
            ? l10n.attentePrix
            : l10n.payerLivraison(fee.toStringAsFixed(2)),
        icon: isPriceLoaded
            ? Icons.local_shipping_outlined
            : Icons.hourglass_top_rounded,
        color: isPriceLoaded
            ? const Color(0xFF10B981)
            : const Color(0xFF94A3B8),
        onPressed: !isPriceLoaded
            ? null
            : () => context.push('/cart/payment', extra: {
          'orderId': _currentOrder?['_id'],
          'title': 'Frais de Livraison PLEXUS',
          'price': fee,
          'sellerId': _currentOrder?['sellerId'],
          'sellerWallet':
          _currentOrder?['sellerWallet'] ?? '',
          'isShippingOnly': true,
        }),
      );
    }

    if (status == "SHIPPED" || status == "DELIVERED_BY_SELLER") {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ActionButton(
            label: l10n.reception,
            icon: Icons.check_circle_outline_rounded,
            color: const Color(0xFF3B82F6),
            onPressed: _confirmReceipt,
          ),
          const SizedBox(width: 8),
          _ActionButton(
            label: 'LITIGE',
            icon: Icons.gavel_rounded,
            color: const Color(0xFFEF4444),
            onPressed: () =>
                context.push('/dispute', extra: _currentOrder),
          ),
        ],
      );
    }
    return const SizedBox.shrink();
  }
}

// ─── Sub-widgets ──────────────────────────────────────────────────────────────

class _ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;

  const _ActionButton({
    required this.label,
    required this.icon,
    required this.color,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final bool disabled = onPressed == null;
    return GestureDetector(
      onTap: onPressed,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding:
        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: disabled
              ? const Color(0xFFE2E8F0)
              : color,
          borderRadius: BorderRadius.circular(10),
          boxShadow: disabled
              ? []
              : [
            BoxShadow(
              color: color.withValues(alpha: 0.25),
              blurRadius: 8,
              offset: const Offset(0, 3),
            )
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 13,
                color: disabled
                    ? const Color(0xFF94A3B8)
                    : Colors.white),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: disabled
                    ? const Color(0xFF94A3B8)
                    : Colors.white,
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}