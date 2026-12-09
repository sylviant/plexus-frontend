import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plexus/blockchain/v2/escrow_v2_calldata.dart';
import 'package:plexus/blockchain/v2/escrow_v2_config.dart';
import 'package:plexus/blockchain/v2/escrow_v2_errors.dart';
import 'package:plexus/blockchain/v2/escrow_v2_models.dart';
import 'package:plexus/blockchain/v2/escrow_v2_ports.dart';
import 'package:plexus/blockchain/v2/escrow_v2_service.dart';

import 'fakes.dart';

// The return steps after PLEXUS approved a return: seller funds postage, buyer ships back, seller confirms or contests.
void main() {
  final golden = jsonDecode(File('test/fixtures/escrow_v2_calldata.json').readAsStringSync()) as Map<String, dynamic>;
  final escrow = golden['escrow'] as String;
  final config = EscrowV2Config(chainId: 97, escrowAddress: escrow, tokenAddress: testTokenAddress, rpcUrl: 'http://x', confirmations: 1);
  final calldata = EscrowV2Calldata();
  const buyerAddr = '0x00000000000000000000000000000000000000b1';
  const sellerAddr = '0x000000000000000000000000000000000000005e';
  final now = DateTime.utc(2026, 1, 1);
  final nowSec = now.millisecondsSinceEpoch ~/ 1000;
  final ref = '0x${'cd' * 32}';
  final postage = BigInt.parse('8500000000000000000'); // 8.50 USDT

  OrderInfo order({int status = OrderInfo.returnApproved, bool funded = false, BigInt? cost, int shippedAt = 0}) => OrderInfo(
        status: status, buyer: buyerAddr, seller: sellerAddr,
        productAmount: BigInt.parse('100000000000000000000'), deliveryAmount: BigInt.parse('10000000000000000000'),
        proposedDelivery: BigInt.zero, adjustmentDeadline: 0,
        returnCost: cost ?? postage, returnReason: 5, returnFunded: funded, shippedAt: shippedAt, returnDeadline: nowSec + 3600,
      );

  late FakeWallet wallet;
  late FakeChain chain;

  EscrowV2Service serviceFor(String address, {BigInt? allowance}) {
    wallet = FakeWallet(address);
    chain = FakeChain(balance: BigInt.parse('1000000000000000000000'), allowanceValue: allowance ?? BigInt.zero);
    wallet.onSent = (tx) {
      if (tx.to == testTokenAddress) chain.allowanceValue = postage;
      chain.receipts[tx.hash] = TxReceiptInfo(success: true, blockNumber: chain.head);
    };
    return EscrowV2Service(config: config, sender: wallet, reader: chain, pollInterval: Duration.zero, clock: () => now);
  }

  test('seller funds the postage: approves exactly the postage, then funds', () async {
    final s = serviceFor(sellerAddr);
    chain.orderInfo = order();
    await s.fundReturnPostageForOrder(ref);
    expect(wallet.sent.length, 2);
    expect(wallet.sent[0].data, calldata.approve(escrow, postage));
    expect(wallet.sent[1].to, escrow);
    expect(wallet.sent[1].data, calldata.fundReturnPostage(ref));
  });

  test('seller funding: no approval when already allowed; refused when already funded or not the seller', () async {
    var s = serviceFor(sellerAddr, allowance: postage);
    chain.orderInfo = order();
    await s.fundReturnPostageForOrder(ref);
    expect(wallet.sent.single.data, calldata.fundReturnPostage(ref));

    s = serviceFor(sellerAddr);
    chain.orderInfo = order(funded: true);
    await expectLater(s.fundReturnPostageForOrder(ref), throwsA(isA<EscrowException>().having((e) => e.code, 'code', 'ALREADY_FUNDED')));

    s = serviceFor(buyerAddr);
    chain.orderInfo = order();
    await expectLater(s.fundReturnPostageForOrder(ref), throwsA(isA<EscrowException>().having((e) => e.code, 'code', 'WRONG_WALLET')));
    expect(wallet.sent, isEmpty);
  });

  test('buyer ships the return once the postage is funded, dated a little in the past', () async {
    final s = serviceFor(buyerAddr);
    chain.orderInfo = order(funded: true);
    await s.markReturnShipped(ref, carrier: 'La Poste', tracking: ' 6A123 ');
    expect(wallet.sent.single.data, calldata.markReturnShipped(ref, EscrowV2Calldata.hashText('La Poste'),
        EscrowV2Calldata.hashText('6A123'), EscrowV2Calldata.bytes32('0x${'00' * 32}'), nowSec - 120));
  });

  test('buyer shipping: never dated before the original shipment; refused before funding or without tracking', () async {
    var s = serviceFor(buyerAddr);
    chain.orderInfo = order(funded: true, shippedAt: nowSec - 10);
    await s.markReturnShipped(ref, carrier: 'DHL', tracking: 'T1');
    expect(wallet.sent.single.data, calldata.markReturnShipped(ref, EscrowV2Calldata.hashText('DHL'),
        EscrowV2Calldata.hashText('T1'), EscrowV2Calldata.bytes32('0x${'00' * 32}'), nowSec - 10));

    s = serviceFor(buyerAddr);
    chain.orderInfo = order();
    await expectLater(s.markReturnShipped(ref, carrier: 'DHL', tracking: 'T1'),
        throwsA(isA<EscrowException>().having((e) => e.code, 'code', 'NOT_FUNDED')));
    chain.orderInfo = order(funded: true);
    await expectLater(s.markReturnShipped(ref, carrier: 'DHL', tracking: '  '),
        throwsA(isA<EscrowException>().having((e) => e.code, 'code', 'NO_TRACKING')));
    chain.orderInfo = order(status: OrderInfo.returnShipped, funded: true);
    await expectLater(s.markReturnShipped(ref, carrier: 'DHL', tracking: 'T1'),
        throwsA(isA<EscrowException>().having((e) => e.code, 'code', 'WRONG_STEP')));
    expect(wallet.sent, isEmpty);
  });

  test('seller confirms or contests the returned item', () async {
    final s = serviceFor(sellerAddr);
    await s.confirmReturnReceived(ref);
    await s.contestReturn(ref, 'Item damaged by the buyer');
    expect(wallet.sent.map((t) => t.data).toList(), [
      calldata.confirmReturnReceived(ref),
      calldata.contestReturn(ref, EscrowV2Calldata.hashText('Item damaged by the buyer')),
    ]);
  });
}
