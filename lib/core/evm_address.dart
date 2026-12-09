import 'package:web3dart/web3dart.dart' show EthereumAddress;

/// Payout networks: EVM only. Must match EVM_NETWORKS in the backend (plexus-backend2/lib/security.js).
const evmPayoutNetworks = ['BSC', 'Ethereum', 'Polygon'];

final _shape = RegExp(r'^0x[0-9a-fA-F]{40}$');

/// Why [input] cannot receive payouts, or null when it is a valid EVM address.
/// Same rules as the backend: 0x + 40 hex characters, not the zero address, and a correct EIP-55 checksum when the
/// address mixes upper and lower case (a one-letter typo then fails). All-lowercase addresses carry no checksum.
String? evmAddressProblem(String input) {
  final s = input.trim();
  if (s.isEmpty) return 'Enter the wallet address.';
  if (!_shape.hasMatch(s)) return 'An address is 0x followed by 40 characters (0-9, a-f).';
  if (RegExp(r'^0x0{40}$').hasMatch(s)) return 'This is the zero address: funds sent there are lost.';
  try {
    EthereumAddress.fromHex(s); // checks the checksum when the case is mixed
  } catch (_) {
    return 'This address has a typo (its checksum does not match). Copy it again from your wallet.';
  }
  return null;
}
