/// The values a person types to sign in. Converted to SIP URIs on use.
final class SipAccount {
  const SipAccount._(this.user, this.server, this.domain);

  /// [server] is a host name or IP address with an optional port.
  factory SipAccount({required String user, required String server}) {
    final name = user.trim();
    final address = server.trim().replaceFirst(
      RegExp('^sips?:', caseSensitive: false),
      '',
    );
    final match = _server.firstMatch(address);
    if (name.isEmpty || name.contains(RegExp(r'[\s@]'))) {
      throw const FormatException('Enter the user name without a domain.');
    }
    if (match == null) {
      throw const FormatException('Enter a server such as sip.example.com.');
    }
    return SipAccount._(name, address, match.group(1)!);
  }

  static final _server = RegExp(
    r'^(\[[0-9a-fA-F:.]+\]|[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?)(?::\d{1,5})?$',
  );

  final String user;
  final String server;
  final String domain;

  String get identity => 'sip:${_escapeUser(user)}@$domain';
  String get registrar => 'sip:$server';

  /// Turns `101`, `101@example.com` or a full SIP URI into a call destination.
  /// A bare number is called on this account's own domain.
  Uri resolve(String input) {
    final text = input.trim();
    final scheme = RegExp('^sips?:', caseSensitive: false).stringMatch(text);
    final rest = text.substring(scheme?.length ?? 0);
    final at = rest.lastIndexOf('@');
    final name = at < 0 ? rest : rest.substring(0, at);
    final host = at < 0 ? domain : rest.substring(at + 1);
    if (name.isEmpty || host.isEmpty || text.contains(RegExp(r'\s'))) {
      throw const FormatException('Enter a number or a SIP address.');
    }
    // An address with a scheme is already a URI, so its user is escaped.
    final user = scheme == null ? _escapeUser(name) : name;
    return Uri.parse('${scheme?.toLowerCase() ?? 'sip:'}$user@$host');
  }

  // '#' would start a URI fragment, so feature codes such as #31# need this.
  static String _escapeUser(String user) => user.replaceAllMapped(
    RegExp(r"[^A-Za-z0-9\-_.!~*'()&=+$,]"),
    (match) => Uri.encodeComponent(match[0]!),
  );
}

/// The short name to show for a remote party that sent no display name.
String shortAddress(Uri? uri) {
  if (uri == null) return 'Unknown';
  final user = uri.path.split('@').first;
  try {
    return Uri.decodeComponent(user);
  } on ArgumentError {
    return user;
  }
}
