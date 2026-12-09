import 'package:flutter_test/flutter_test.dart';
import 'package:plexus/core/evm_address.dart';

void main() {
  const good = '0x976909FD6E51dA26Ad1c14B78739711dCF07037d';

  test('valid addresses pass, with or without checksum', () {
    expect(evmAddressProblem(good), isNull);
    expect(evmAddressProblem(' ${good.toLowerCase()} '), isNull);
  });

  test('a one-letter typo in a checksummed address is caught', () {
    expect(evmAddressProblem('${good.substring(0, good.length - 1)}D'), contains('typo'));
  });

  test('wrong shape, zero address and non-EVM addresses are refused', () {
    expect(evmAddressProblem(''), isNotNull);
    expect(evmAddressProblem('0x9769'), isNotNull);
    expect(evmAddressProblem(good.substring(2)), isNotNull, reason: '0x is required');
    expect(evmAddressProblem('0x${'0' * 40}'), contains('zero address'));
    expect(evmAddressProblem('TXYZnotAnEvmAddress1234567'), isNotNull);
  });

  test('networks match the backend list', () {
    expect(evmPayoutNetworks, ['BSC', 'Ethereum', 'Polygon']);
  });
}
