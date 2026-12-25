/// How the ping of a server is measured (owner, trial run 21.12.2026).
enum FreedoomPingMethod {
  /// «Ping Freedoom»: a first request through the server opens the
  /// connection and proves the server works; the samples are later requests
  /// over that same connection (no handshakes in the figure).
  freedoom,

  /// TCP: only the TCP handshake with the server address, without the VPN
  /// protocol. Hysteria servers (UDP) give no answer here.
  tcp,

  /// Through the server, a new connection every sample, request GET.
  get,

  /// Through the server, a new connection every sample, request HEAD.
  head,

  /// «Автовыбор»: the method used so far (libXray, a new connection through
  /// the server every sample).
  classic;

  /// The methods the person can choose in «Ручной выбор».
  static const choosable = [freedoom, tcp, get, head];

  static FreedoomPingMethod of(String? name) => values.firstWhere(
    (value) => value.name == name && value != classic,
    orElse: () => freedoom,
  );
}
