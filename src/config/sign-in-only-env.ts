import type { z } from "zod";
import { appClientSecret, appOrigin, checkDevPair } from "./primary-app-env.js";

/**
 * Tiểu Đệ and Hành Trình (primary tenant only). Each is optional and
 * all-or-nothing: the IdP registers an app's web client only when both its
 * origin and its client secret are set, and boots as before when neither is.
 */
export const signInOnlyEnvShape = {
	TIEUDE_WEB_URL: appOrigin,
	TIEUDE_WEB_CLIENT_SECRET: appClientSecret.optional(),
	HANHTRINH_WEB_URL: appOrigin,
	HANHTRINH_WEB_CLIENT_SECRET: appClientSecret.optional(),
};

/** The origin variables, which must be public https in production. */
export const SIGN_IN_ONLY_URL_KEYS = [
	"TIEUDE_WEB_URL",
	"HANHTRINH_WEB_URL",
] as const;

/** Reports an app of which only the URL or the secret is set. */
export function checkSignInOnlyGroups(
	env: Readonly<Record<string, unknown>>,
	ctx: z.RefinementCtx,
): void {
	checkDevPair(env, "TIEUDE_WEB_URL", "TIEUDE_WEB_CLIENT_SECRET", ctx);
	checkDevPair(env, "HANHTRINH_WEB_URL", "HANHTRINH_WEB_CLIENT_SECRET", ctx);
}
