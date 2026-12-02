import { decodeJwt } from "jose";
import * as client from "openid-client";
import {
	afterAll,
	afterEach,
	beforeAll,
	describe,
	expect,
	it,
	vi,
} from "vitest";
import { DEVICE_CODE_GRANT, STATIC_CLIENT_IDS } from "../oidc/clients.js";
import { collectionNameFor } from "../oidc/mongo-adapter.js";
import { approveDevice, discoverClient } from "./helpers/flows.js";
import { type TestIdp, startTestIdp } from "./helpers/test-idp.js";
import { RESOURCES } from "./helpers/test-tenant.js";

const AGENT = STATIC_CLIENT_IDS.tuneloAgent;
const DAY_MS = 24 * 60 * 60 * 1000;
const SCOPE =
	"openid offline_access tunnels:open tunnels:read chat:read chat:write machines:write mock:read mock:write client:read client:write client:send kb:read kb:write ht:read ht:write";
const { tunnel, chatMcp, localmanMcp, kbMcp, hanhtrinhMcp } = RESOURCES;

let idp: TestIdp;

beforeAll(async () => {
	// Each device login makes several device-endpoint requests; this file signs in more often than the limit allows.
	idp = await startTestIdp({ interactions: "auto", rateLimits: [] });
});

afterAll(async () => {
	await idp?.close();
});

afterEach(() => {
	vi.useRealTimers();
});

function claimsOf(accessToken: string): { aud: unknown; scope: unknown } {
	const { aud, scope, client_id } = decodeJwt(accessToken);
	expect(client_id).toBe(AGENT);
	return { aud, scope };
}

async function grantIdOf(refreshToken: string): Promise<string | undefined> {
	const doc = await idp.db
		.collection<{ _id: string; grantId?: string }>(
			collectionNameFor("RefreshToken"),
		)
		.findOne({ _id: refreshToken });
	return doc?.grantId;
}

/** The agent signs in "now" for `resources`; the token is for the tunnel. */
async function agentLogin(
	resources: readonly string[],
	scope: string = SCOPE,
): Promise<{
	config: client.Configuration;
	tokens: client.TokenEndpointResponse;
	start: number;
}> {
	const start = Date.now();
	vi.useFakeTimers({ toFake: ["Date"], now: start });
	const config = await discoverClient(idp, AGENT, client.None());
	const body = new URLSearchParams({ scope });
	for (const resource of resources) body.append("resource", resource);
	const authorization = await client.initiateDeviceAuthorization(config, body);
	const page = await approveDevice(
		authorization.verification_uri,
		authorization.user_code,
	);
	expect(page.status).toBe(200);
	const tokens = await client.genericGrantRequest(config, DEVICE_CODE_GRANT, {
		device_code: authorization.device_code,
		resource: tunnel,
	});
	return { config, tokens, start };
}

/** Error code of a refresh, or "accepted". */
function refreshOutcome(
	config: client.Configuration,
	refreshToken: string,
	resource: string,
): Promise<string> {
	return client
		.refreshTokenGrant(config, refreshToken, { resource })
		.then(() => "accepted")
		.catch((error: { error?: string }) => error.error ?? "error");
}

describe("one tunelo-agent grant, three resources", () => {
	it("refreshes into tokens for each resource, rotating within one grant past 90 days", async () => {
		const { config, tokens, start } = await agentLogin([
			tunnel,
			chatMcp,
			localmanMcp,
		]);
		expect(claimsOf(tokens.access_token)).toEqual({
			aud: tunnel,
			scope: "tunnels:open tunnels:read",
		});
		const steps: readonly [number, string, string][] = [
			[29, chatMcp, "chat:read chat:write machines:write kb:read kb:write"],
			[
				58,
				localmanMcp,
				"mock:read mock:write client:read client:write client:send machines:write",
			],
			[87, tunnel, "tunnels:open tunnels:read"],
			// Past the 90-day cap of other clients: the device grant slides on.
			[116, chatMcp, "chat:read chat:write machines:write kb:read kb:write"],
		];
		const refreshTokens = [tokens.refresh_token ?? ""];
		for (const [day, resource, scope] of steps) {
			vi.setSystemTime(start + day * DAY_MS);
			const next = await client.refreshTokenGrant(
				config,
				refreshTokens.at(-1) ?? "",
				{ resource },
			);
			const claims = claimsOf(next.access_token);
			expect(claims.aud).toBe(resource);
			expect(String(claims.scope).split(" ").sort()).toEqual(
				scope.split(" ").sort(),
			);
			refreshTokens.push(next.refresh_token ?? "");
		}
		expect(new Set(refreshTokens).size).toBe(refreshTokens.length);
		const grantId = await grantIdOf(refreshTokens[0] ?? "");
		expect(grantId).toEqual(expect.any(String));
		const grants = await Promise.all(refreshTokens.slice(1).map(grantIdOf));
		expect(grants.every((id) => id === grantId)).toBe(true);
		const grantDocs = idp.db.collection<{ _id: string; expiresAt?: Date }>(
			collectionNameFor("Grant"),
		);
		const grant = await grantDocs.findOne({ _id: grantId ?? "" });
		expect(grant?.expiresAt?.getTime()).toBeGreaterThan(
			start + (116 + 30) * DAY_MS - 2_000,
		);
	});

	it("refreshes into a Knowledge Base token carrying kb:read and kb:write only", async () => {
		const { config, tokens } = await agentLogin([
			tunnel,
			chatMcp,
			localmanMcp,
			kbMcp,
			hanhtrinhMcp,
		]);
		const next = await client.refreshTokenGrant(
			config,
			tokens.refresh_token ?? "",
			{ resource: kbMcp },
		);
		expect(claimsOf(next.access_token)).toEqual({
			aud: kbMcp,
			scope: "kb:read kb:write",
		});
		const chat = await client.refreshTokenGrant(
			config,
			next.refresh_token ?? "",
			{ resource: chatMcp },
		);
		expect(claimsOf(chat.access_token).aud).toBe(chatMcp);
	});

	it("refreshes into a Hành Trình token carrying ht:read and ht:write only", async () => {
		const { config, tokens } = await agentLogin([
			tunnel,
			chatMcp,
			localmanMcp,
			kbMcp,
			hanhtrinhMcp,
		]);
		const next = await client.refreshTokenGrant(
			config,
			tokens.refresh_token ?? "",
			{ resource: hanhtrinhMcp },
		);
		expect(claimsOf(next.access_token)).toEqual({
			aud: hanhtrinhMcp,
			scope: "ht:read ht:write",
		});
		const kb = await client.refreshTokenGrant(
			config,
			next.refresh_token ?? "",
			{ resource: kbMcp },
		);
		expect(claimsOf(kb.access_token)).toEqual({
			aud: kbMcp,
			scope: "kb:read kb:write",
		});
	});

	it("refreshes into a Hành Trình token carrying ht:money only when the login asked for it", async () => {
		const { config, tokens } = await agentLogin(
			[tunnel, chatMcp, localmanMcp, kbMcp, hanhtrinhMcp],
			`${SCOPE} ht:money`,
		);
		const next = await client.refreshTokenGrant(
			config,
			tokens.refresh_token ?? "",
			{ resource: hanhtrinhMcp },
		);
		expect(claimsOf(next.access_token)).toEqual({
			aud: hanhtrinhMcp,
			scope: "ht:read ht:write ht:money",
		});
		const chat = await client.refreshTokenGrant(
			config,
			next.refresh_token ?? "",
			{ resource: chatMcp },
		);
		expect(String(claimsOf(chat.access_token).scope)).not.toContain("ht:");
	});

	// A machine signed in before Knowledge Base existed holds a grant for the
	// three older resources: it keeps refreshing them, and Knowledge Base is
	// refused until the machine signs in again.
	it("keeps an older three-resource login working and refuses it Knowledge Base", async () => {
		const older =
			"openid offline_access tunnels:open tunnels:read chat:read chat:write machines:write mock:read mock:write client:read client:write client:send";
		const { config, tokens } = await agentLogin(
			[tunnel, chatMcp, localmanMcp],
			older,
		);
		const chat = await client.refreshTokenGrant(
			config,
			tokens.refresh_token ?? "",
			{ resource: chatMcp },
		);
		expect(claimsOf(chat.access_token)).toEqual({
			aud: chatMcp,
			scope: expect.stringContaining("chat:read"),
		});
		// The Knowledge Base in Chat needs a new device login: the old grant
		// keeps the Chat scopes it was approved with.
		expect(String(claimsOf(chat.access_token).scope)).not.toContain("kb:");
		expect(await refreshOutcome(config, chat.refresh_token ?? "", kbMcp)).toBe(
			"invalid_target",
		);
	});

	// A machine signed in before Hành Trình existed holds a grant for the four
	// older resources: it keeps refreshing them, Knowledge Base included, and
	// Hành Trình is refused until the machine signs in again.
	it("keeps an older four-resource login working and refuses it Hành Trình", async () => {
		const older =
			"openid offline_access tunnels:open tunnels:read chat:read chat:write machines:write mock:read mock:write client:read client:write client:send kb:read kb:write";
		const { config, tokens } = await agentLogin(
			[tunnel, chatMcp, localmanMcp, kbMcp],
			older,
		);
		const kb = await client.refreshTokenGrant(
			config,
			tokens.refresh_token ?? "",
			{ resource: kbMcp },
		);
		expect(claimsOf(kb.access_token)).toEqual({
			aud: kbMcp,
			scope: "kb:read kb:write",
		});
		expect(
			await refreshOutcome(config, kb.refresh_token ?? "", hanhtrinhMcp),
		).toBe("invalid_target");
	});

	// A refused refresh still spends its refresh token (oidc-provider consumes
	// it first): the agent must name only resources of its device login, or
	// sign in again.
	it("refuses a resource that was not part of the device login, spending the refresh token", async () => {
		const { config, tokens } = await agentLogin([tunnel]);
		expect(
			await refreshOutcome(config, tokens.refresh_token ?? "", chatMcp),
		).toBe("invalid_target");
		expect(
			await refreshOutcome(config, tokens.refresh_token ?? "", tunnel),
		).toBe("invalid_grant");
	});

	// With three resources in the grant, a request naming none cannot pick
	// one: the device code or refresh token is spent and the machine must
	// sign in again. The agent always sends `resource`.
	it("refuses a device code exchange without resource, spending the approved code", async () => {
		const config = await discoverClient(idp, AGENT, client.None());
		const body = new URLSearchParams({ scope: SCOPE });
		for (const resource of [tunnel, chatMcp, localmanMcp]) {
			body.append("resource", resource);
		}
		const authorization = await client.initiateDeviceAuthorization(
			config,
			body,
		);
		await approveDevice(
			authorization.verification_uri,
			authorization.user_code,
		);
		const redeem = (params: Record<string, string>) =>
			client
				.genericGrantRequest(config, DEVICE_CODE_GRANT, {
					device_code: authorization.device_code,
					...params,
				})
				.then(() => "accepted")
				.catch((error: { error?: string }) => error.error ?? "error");
		expect(await redeem({})).toBe("invalid_target");
		expect(await redeem({ resource: tunnel })).toBe("invalid_grant");
	});

	it("refuses a refresh without resource, spending the refresh token", async () => {
		const { config, tokens } = await agentLogin([tunnel, chatMcp, localmanMcp]);
		const refreshToken = tokens.refresh_token ?? "";
		const outcome = await client
			.refreshTokenGrant(config, refreshToken, { scope: "chat:read" })
			.then(() => "accepted")
			.catch((error: { error?: string }) => error.error ?? "error");
		expect(outcome).toBe("invalid_target");
		expect(await refreshOutcome(config, refreshToken, chatMcp)).toBe(
			"invalid_grant",
		);
	});

	it("refuses a resource outside its allowed list, spending the refresh token", async () => {
		const { config, tokens } = await agentLogin([tunnel, chatMcp, localmanMcp]);
		expect(
			await refreshOutcome(
				config,
				tokens.refresh_token ?? "",
				RESOURCES.scribeMcp,
			),
		).toBe("invalid_target");
		expect(
			await refreshOutcome(config, tokens.refresh_token ?? "", tunnel),
		).toBe("invalid_grant");
	});

	it("revokes the whole grant when a rotated refresh token is replayed", async () => {
		const { config, tokens } = await agentLogin([tunnel, chatMcp, localmanMcp]);
		const first = tokens.refresh_token ?? "";
		const next = await client.refreshTokenGrant(config, first, {
			resource: chatMcp,
		});
		expect(await refreshOutcome(config, first, localmanMcp)).toBe(
			"invalid_grant",
		);
		expect(
			await refreshOutcome(config, next.refresh_token ?? "", localmanMcp),
		).toBe("invalid_grant");
	});
});
