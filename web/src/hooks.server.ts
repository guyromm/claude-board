// "Sign in with auth.webgma.co.il" (#275/5, doc:auth-integration). The UI is client-rendered (ssr = false), so only
// the /auth/* routes need the server-side session: /auth/token hands the 15-min auth token to the browser.
import { authenticate } from '#lib/server/auth.js';

// what the pages may talk to besides themselves: the board's API, the sign-in, the agents' chat APIs (CHAT_APIS, space-separated)
const origin = (u?: string) => { try { return u ? new URL(u).origin : ''; } catch { return ''; } };
const CONNECT = [...new Set([origin(process.env.PUBLIC_API_URL), 'https://auth.webgma.co.il', ...(process.env.CHAT_APIS ?? '').split(/\s+/).map(origin)])].filter(Boolean).join(' ');
const HOST = new URL(process.env.ORIGIN || process.env.PUBLIC_ORIGIN || 'http://localhost').hostname;
const FRAMES = HOST.split('.').length > 3 ? `https://*.${HOST.split('.').slice(1).join('.')}` : ''; // agents' own chats, until #1753 is done

export const handle = async ({ event, resolve }: { event: any; resolve: (e: any) => Promise<Response> }) => {
	event.locals.auth = null;
	if (event.url.pathname.startsWith('/auth/')) await authenticate(event);
	const r: Response = await resolve(event);
	const policy = r.headers.get('content-security-policy');
	if (policy) r.headers.set('content-security-policy', policy.replace("connect-src 'self'", `connect-src 'self' ${CONNECT}`).replace("frame-src 'self'", `frame-src 'self' ${FRAMES}`));
	return r;
};
