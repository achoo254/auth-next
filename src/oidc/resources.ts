import {
	type Client,
	type KoaContextWithOIDC,
	type ResourceServer,
	errors,
} from "oidc-provider";
import type { TenantResources } from "../tenants/tenant-resources.js";
import { SIGNING_ALG } from "./jwks.js";

/** Localman API scopes, shared by the web API and its MCP endpoint. */
export const LOCALMAN_SCOPES = [
	"mock:read",
	"mock:write",
	"client:read",
	"client:write",
	"client:send",
] as const;

/**
 * Lets an MCP client mint Localman credentials for the user (personal access
 * tokens, service account secrets, access keys). Only the MCP resource has
 * it, and no client holds it by default: a DCR client must register it
 * explicitly, and consent shows it with a warning.
 */
export const CREDENTIALS_SCOPE = "credentials:write";

/** Scopes the Localman MCP endpoint accepts. */
export const LOCALMAN_MCP_SCOPES = [...LOCALMAN_SCOPES, CREDENTIALS_SCOPE];

export const TUNNEL_SCOPES = ["tunnels:open", "tunnels:read"] as const;

/**
 * Lets an MCP client point a Chat bot's webhook elsewhere, rotate its token
 * and delete it. Like `credentials:write`, no client holds it by default: a
 * DCR client must register it explicitly, and consent shows it with a
 * warning.
 */
export const BOTS_ADMIN_SCOPE = "bots:admin";

/**
 * Lets the Tunelo machine agent add the machine it runs on to the user's
 * machines in Chat and Localman. Like `bots:admin`, it is kept out of every
 * shared scope list: only `TUNELO_AGENT_CLIENT_ID` holds it, and only on
 * the Chat and Localman MCP resources (`resourceServerInfo`).
 */
export const MACHINES_WRITE_SCOPE = "machines:write";

/**
 * The Tunelo machine agent (`tunelo-agent-client.ts`), the only client
 * whose Chat and Localman tokens may carry `machines:write`. Declared here
 * because scopes by resource are declared only in this file.
 */
export const TUNELO_AGENT_CLIENT_ID = "tunelo-agent";

/** Scopes the Chat MCP endpoint accepts. */
export const CHAT_MCP_SCOPES = [
	"chat:read",
	"chat:write",
	"bots:read",
	"bots:write",
	BOTS_ADMIN_SCOPE,
] as const;

/**
 * Scopes the Scribe MCP endpoint accepts: read only. An AI tool can read
 * recordings, transcripts, summaries, translations and usage, search them
 * and ask questions about them, but cannot upload, transcribe, edit, share
 * or delete anything.
 */
export const SCRIBE_MCP_SCOPES = ["scribe:read"] as const;

/**
 * Knowledge Base scopes: read the documents the user may read (private
 * ones included) and save a private note. The Knowledge Base lives inside
 * Chat and has no resource of its own (its old `kb.<domain>/mcp` was
 * removed); only the Tunelo agent's Chat MCP tokens carry these scopes
 * (`scopesOf`).
 */
export const KB_MCP_SCOPES = ["kb:read", "kb:write"] as const;

/**
 * Scopes the Hành Trình MCP endpoint accepts: read and write the user's
 * career journey data, `ht:money` on top to see or change its amounts
 * (income, salary, income goals), and `ht:intel` to hand over security news
 * the owner's own machine read (it lets a token call one tool and nothing
 * else). Only the Tunelo agent may target this resource; DCR clients cannot.
 */
export const HANHTRINH_MCP_SCOPES = [
	"ht:read",
	"ht:write",
	"ht:money",
	"ht:intel",
] as const;

/**
 * The linked Telegram chat, at userinfo only; just `localman-web` may ask
 * (its own bot sends the user's notifications there).
 */
export const TELEGRAM_SCOPE = "telegram";

/**
 * Manages the account itself through /api/account; only the iOS account
 * app (`account-ios`) holds it. Carried by its opaque access token, never
 * by a resource (audience-bound JWT).
 */
export const ACCOUNT_SCOPE = "account";

/** Every scope the issuer supports: OIDC scopes plus all resource scopes. */
export const SUPPORTED_SCOPES = [
	"openid",
	"offline_access",
	"profile",
	"email",
	TELEGRAM_SCOPE,
	ACCOUNT_SCOPE,
	...LOCALMAN_MCP_SCOPES,
	...TUNNEL_SCOPES,
	...CHAT_MCP_SCOPES,
	...SCRIBE_MCP_SCOPES,
	...KB_MCP_SCOPES,
	...HANHTRINH_MCP_SCOPES,
	MACHINES_WRITE_SCOPE,
];

const ACCESS_TOKEN_TTL_SECONDS = 15 * 60;

/** Client metadata listing the resource indicators a client may target. */
export const ALLOWED_RESOURCES_PROPERTY = "allowed_resources";

/**
 * How a tenant's resources are issued: which indicators exist, which scopes
 * each carries, and which a client may target. Built once per tenant, so a
 * token for one tenant's app can never name another tenant's audience.
 */
export interface ResourcePolicy {
	readonly resources: TenantResources;
	isResourceIndicator(value: unknown): value is string;
	allowedResourcesOf(client: Client): readonly string[];
	/** `features.resourceIndicators.getResourceServerInfo` of oidc-provider. */
	getResourceServerInfo(
		ctx: KoaContextWithOIDC,
		resourceIndicator: string,
		client: Client,
	): Promise<ResourceServer>;
	/**
	 * How tokens for `resource` are issued to `clientId`, whichever grant
	 * issues them; without a client, the resource's own scopes only.
	 */
	resourceServerInfo(resource: string, clientId?: string): ResourceServer;
	/** `features.resourceIndicators.defaultResource` of oidc-provider. */
	defaultResource(
		ctx: KoaContextWithOIDC,
		client: Client,
		oneOf?: readonly string[],
	): Promise<string | readonly string[] | undefined>;
}

export function createResourcePolicy(
	resources: TenantResources,
): ResourcePolicy {
	const scopesByResource = new Map<string, readonly string[]>([
		[resources.localman, LOCALMAN_SCOPES],
		[resources.localmanMcp, LOCALMAN_MCP_SCOPES],
		[resources.tunnel, TUNNEL_SCOPES],
		[resources.chatMcp, CHAT_MCP_SCOPES],
		[resources.scribeMcp, SCRIBE_MCP_SCOPES],
		[resources.hanhtrinhMcp, HANHTRINH_MCP_SCOPES],
	]);
	const isResourceIndicator = (value: unknown): value is string =>
		typeof value === "string" && scopesByResource.has(value);
	const allowedResourcesOf = (client: Client): readonly string[] => {
		const value: unknown = client[ALLOWED_RESOURCES_PROPERTY];
		return Array.isArray(value) ? value.filter(isResourceIndicator) : [];
	};
	const machineResources: ReadonlySet<string> = new Set([
		resources.chatMcp,
		resources.localmanMcp,
	]);
	const scopesOf = (resource: string, clientId?: string): string[] => {
		const scopes = [...(scopesByResource.get(resource) ?? [])];
		if (clientId === TUNELO_AGENT_CLIENT_ID && machineResources.has(resource)) {
			scopes.push(MACHINES_WRITE_SCOPE);
		}
		// The Knowledge Base lives inside Chat: the agent reads and writes it
		// through the Chat MCP resource. Kept out of CHAT_MCP_SCOPES so no
		// other client (a DCR one included) can ask for it there.
		if (clientId === TUNELO_AGENT_CLIENT_ID && resource === resources.chatMcp) {
			scopes.push(...KB_MCP_SCOPES);
		}
		return scopes;
	};
	const resourceServerInfo = (
		resource: string,
		clientId?: string,
	): ResourceServer => ({
		scope: scopesOf(resource, clientId).join(" "),
		audience: resource,
		accessTokenTTL: ACCESS_TOKEN_TTL_SECONDS,
		accessTokenFormat: "jwt",
		jwt: { sign: { alg: SIGNING_ALG } },
	});
	return {
		resources,
		isResourceIndicator,
		allowedResourcesOf,
		resourceServerInfo,
		/**
		 * Access tokens are short-lived ES256 JWTs whose `aud` is the
		 * resource, so each app verifies them offline against the JWKS. A
		 * client only receives tokens for resources pre-registered in its
		 * `allowed_resources`.
		 */
		async getResourceServerInfo(_ctx, resourceIndicator, client) {
			if (
				!isResourceIndicator(resourceIndicator) ||
				!allowedResourcesOf(client).includes(resourceIndicator)
			) {
				throw new errors.InvalidTarget(
					"resource is not allowed for this client",
				);
			}
			return resourceServerInfo(resourceIndicator, client.clientId);
		},
		/**
		 * When a request names no resource but asks for scopes of exactly
		 * one of the client's allowed resources, that resource is implied;
		 * so a Tunelo or MCP token is always audience-bound (a DCR client
		 * holding several MCP resources is routed by the scopes it asks for).
		 * A plain OpenID request (`openid profile email`) gets no resource
		 * and therefore an opaque access token for /me; a request whose
		 * scopes span several resources gets none either, so it never gets
		 * a token for an audience it did not name.
		 */
		async defaultResource(ctx, client, oneOf) {
			if (oneOf) return oneOf;
			const scope = ctx.oidc.params?.scope;
			const requested = new Set(
				typeof scope === "string" ? scope.split(" ") : [],
			);
			const matching = allowedResourcesOf(client).filter((resource) =>
				(scopesByResource.get(resource) ?? []).some((value) =>
					requested.has(value),
				),
			);
			return matching.length === 1 ? matching[0] : undefined;
		},
	};
}
