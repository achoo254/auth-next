import type { MessageKey } from "../i18n/dictionaries.js";
import type { Translator } from "../i18n/translator.js";
import { STATIC_CLIENT_IDS } from "../oidc/clients.js";
import { OIDC_ROUTES } from "../oidc/provider.js";
import { resourcesFor } from "../tenants/tenant-resources.js";
import type { Tenant } from "../tenants/tenant.js";
import { type SafeHtml, html } from "../ui/html.js";
import type { AppIconName } from "./app-marks.js";

/** Where the apps that sign in through this IdP live: the tenant's. */
export type AppDirectoryTenant = Pick<Tenant, "issuer" | "domain" | "webApps">;

/** One palette hue per app, from the data-viz tokens (apps.css). */
export type AppTone = "violet" | "cyan" | "green" | "amber" | "blue" | "red";

/** One app on the page; `id` is its `client_id` when it has a fixed one. */
export interface ListedApp {
	readonly id: string;
	readonly name: string;
	readonly tone: AppTone;
	readonly icon: AppIconName;
	readonly kind: MessageKey;
	readonly description: MessageKey;
	/** "How to sign in", in markup (it can name a command or an address). */
	readonly signIn: SafeHtml;
	/** Web apps get an "Open" button; CLI and MCP have nothing to open. */
	readonly href?: string;
}

function code(value: string): SafeHtml {
	return html`<code class="mono">${value}</code>`;
}

/**
 * The first-party apps of src/oidc/clients.ts, plus the MCP clients that
 * register themselves for the MCP resources of Localman and Chat, the
 * optional web apps once configured, and Scribe MCP once Scribe is.
 */
export function listedApps(
	tenant: AppDirectoryTenant,
	i18n: Translator,
): ListedApp[] {
	const deviceUrl = new URL(OIDC_ROUTES.code_verification, tenant.issuer).href;
	return [
		webApp(LOCALMAN_WEB, tenant.webApps.localman, i18n),
		{
			id: "localman-mcp",
			name: "Localman MCP",
			tone: "cyan",
			icon: "mcp",
			kind: "apps.kind.mcp",
			description: "apps.localmanMcp.description",
			signIn: i18n.rich("apps.localmanMcp.signIn", {
				address: code(resourcesFor(tenant.domain).localmanMcp),
			}),
		},
		{
			id: STATIC_CLIENT_IDS.tuneloCli,
			name: "Tunelo CLI",
			tone: "green",
			icon: "terminal",
			kind: "apps.kind.cli",
			description: "apps.tuneloCli.description",
			signIn: i18n.rich("apps.tuneloCli.signIn", {
				command: code("tunelo login"),
				device: html`<a class="link" href="${deviceUrl}">${deviceUrl}</a>`,
			}),
		},
		webApp(TUNELO_WEB, tenant.webApps.tunelo, i18n),
		webApp(CHAT_WEB, tenant.webApps.chat, i18n),
		chatMcp(tenant, i18n),
		...OPTIONAL_WEB_APPS.flatMap((app) => {
			const href = tenant.webApps[app.key];
			return href ? [webApp(app, href, i18n)] : [];
		}),
		...(tenant.webApps.scribe ? [scribeMcp(tenant, i18n)] : []),
	];
}

function chatMcp(tenant: AppDirectoryTenant, i18n: Translator): ListedApp {
	return {
		id: "chat-mcp",
		name: "Chat MCP",
		tone: "blue",
		icon: "mcp",
		kind: "apps.kind.mcp",
		description: "apps.chatMcp.description",
		signIn: i18n.rich("apps.chatMcp.signIn", {
			address: code(resourcesFor(tenant.domain).chatMcp),
		}),
	};
}

function scribeMcp(tenant: AppDirectoryTenant, i18n: Translator): ListedApp {
	return {
		id: "scribe-mcp",
		name: "Scribe MCP",
		tone: "red",
		icon: "mcp",
		kind: "apps.kind.mcp",
		description: "apps.scribeMcp.description",
		signIn: i18n.rich("apps.scribeMcp.signIn", {
			address: code(resourcesFor(tenant.domain).scribeMcp),
		}),
	};
}

/** A web app with a page of its own, keyed by its `Tenant.webApps` entry. */
export interface WebAppEntry {
	readonly key: WebAppKey;
	readonly id: string;
	readonly name: string;
	readonly tone: AppTone;
	readonly icon: AppIconName;
	readonly description: MessageKey;
	readonly signIn: MessageKey;
}

/**
 * The `Tenant.webApps` entries offered as apps; each key is also the app's
 * id in the shared cross-sell table. Tiểu Đệ keeps its client (the owner's
 * dashboard signs in) but is a private tool of the owner, not offered.
 * Knowledge Base moved into Chat and has no `webApps` entry; its old
 * clients are off in production since its site was removed (2026-12-03).
 */
export type WebAppKey = Exclude<keyof Tenant["webApps"], "tieude">;

const LOCALMAN_WEB: WebAppEntry = {
	key: "localman",
	id: STATIC_CLIENT_IDS.localmanWeb,
	name: "Localman",
	tone: "violet",
	icon: "localman",
	description: "apps.localmanWeb.description",
	signIn: "apps.localmanWeb.signIn",
};

const TUNELO_WEB: WebAppEntry = {
	key: "tunelo",
	id: STATIC_CLIENT_IDS.tuneloWeb,
	name: "Tunelo",
	tone: "amber",
	icon: "tunnel",
	description: "apps.tuneloWeb.description",
	signIn: "apps.tuneloWeb.signIn",
};

const CHAT_WEB: WebAppEntry = {
	key: "chat",
	id: STATIC_CLIENT_IDS.chatWeb,
	name: "Chat",
	tone: "blue",
	icon: "chat",
	description: "apps.chatWeb.description",
	signIn: "apps.chatWeb.signIn",
};

/**
 * Web apps listed only once their client is configured (their `webApps`
 * entry is set from the environment): Scribe, Hành Trình.
 */
const OPTIONAL_WEB_APPS: readonly WebAppEntry[] = [
	{
		key: "scribe",
		id: STATIC_CLIENT_IDS.scribeWeb,
		name: "Scribe",
		tone: "red",
		icon: "scribe",
		description: "apps.scribeWeb.description",
		signIn: "apps.scribeWeb.signIn",
	},
	{
		key: "hanhtrinh",
		id: STATIC_CLIENT_IDS.hanhtrinhWeb,
		name: "Hành Trình",
		tone: "violet",
		icon: "hanhtrinh",
		description: "apps.hanhtrinhWeb.description",
		signIn: "apps.hanhtrinhWeb.signIn",
	},
];

/** Every web app offered to the account, the always-there ones first. */
export const WEB_APPS: readonly WebAppEntry[] = [
	CHAT_WEB,
	LOCALMAN_WEB,
	TUNELO_WEB,
	...OPTIONAL_WEB_APPS,
];

function webApp(app: WebAppEntry, href: string, i18n: Translator): ListedApp {
	return {
		id: app.id,
		name: app.name,
		tone: app.tone,
		icon: app.icon,
		kind: "apps.kind.web",
		description: app.description,
		signIn: html`${i18n.t(app.signIn)}`,
		href,
	};
}
