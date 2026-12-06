/**
 * Optional Host-header allow-list (`ALLOWED_HOSTS`, comma-separated).
 *
 * Without a password the server would answer any Host, which lets a web page
 * open in a browser on the same machine reach it through DNS rebinding (its own
 * domain re-pointed at 127.0.0.1) and drive the API. Listing the names the app
 * is really reached by closes that: any other Host gets a 421.
 *
 * Unset or empty means "allow everything", i.e. the old behaviour. An entry with
 * a port (`localhost:4923`) must match exactly; one without matches that host on
 * any port.
 */
export function parseAllowedHosts(value: string | undefined): string[] {
	return (value ?? '')
		.split(',')
		.map((h) => h.trim().toLowerCase())
		.filter(Boolean);
}

/** The host part of a Host header, without the port (IPv6 literals keep their brackets). */
function hostname(host: string): string {
	if (host.startsWith('[')) {
		const end = host.indexOf(']');
		return end === -1 ? host : host.slice(0, end + 1);
	}
	const colon = host.lastIndexOf(':');
	return colon === -1 ? host : host.slice(0, colon);
}

export function isHostAllowed(hostHeader: string | null, allowed: string[]): boolean {
	if (allowed.length === 0) return true;
	if (!hostHeader) return false;
	const host = hostHeader.trim().toLowerCase().replace(/\.$/, '');
	const name = hostname(host).replace(/\.$/, '');
	return allowed.some((entry) => entry === host || entry === name);
}
