/// OneXray functions hidden in FreedoomVPN (owner decision of 18.12.2026):
/// they stay in the code, untouched, and are only not shown, so they can be
/// brought back later.
///
/// To bring all of them back: build with
/// `--dart-define=FREEDOOM_ONEXRAY_EXTRAS=true`, or set the default below
/// to `true`. To bring back one function: remove it from the list where it
/// is hidden (`AppPrimaryDestination.freedoomHidden`,
/// `AppPageDestination.freedoomDisabled`) or drop the
/// `freedoomOneXrayExtras` condition at its place; every place is marked
/// with «FreedoomVPN: hidden OneXray function».
///
/// Hidden in the working App: the Servers, Routing and Xray tabs; server
/// import, editing, groups and order; routing modes, direct regions and
/// rules; routing data; sharing; subscription editing; the local HTTP API;
/// backups; Android automation; OneXray updates; the first-run direct
/// region step; the routing and provider configuration rows of the main
/// screen; «Clear connection resources»; tunnel DNS and IPv6 (the per-app
/// VPN choice stays).
const freedoomOneXrayExtras = bool.fromEnvironment('FREEDOOM_ONEXRAY_EXTRAS');
