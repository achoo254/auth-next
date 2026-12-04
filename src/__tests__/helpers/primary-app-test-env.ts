import { randomBytes } from "node:crypto";

/*
 * Client secrets and local origins of the primary-tenant apps (Scribe,
 * Tiểu Đệ, Hành Trình) in the test IdP: all their clients
 * exist.
 */

export const SCRIBE_WEB_SECRET = randomBytes(32).toString("base64url");
export const SCRIBE_WEB_DEV_SECRET = randomBytes(32).toString("base64url");
/** A developer's local Scribe, served the scribe-web-dev client. */
export const SCRIBE_WEB_DEV_URL = "http://localhost:5174";

export const TIEUDE_WEB_SECRET = randomBytes(32).toString("base64url");
export const TIEUDE_WEB_URL = "https://tieude.hoandat.com";
export const HANHTRINH_WEB_SECRET = randomBytes(32).toString("base64url");
export const HANHTRINH_WEB_URL = "https://hanhtrinh.hoandat.com";

/** The environment that turns those clients on. */
export const PRIMARY_APP_TEST_ENV = {
	TIEUDE_WEB_URL,
	TIEUDE_WEB_CLIENT_SECRET: TIEUDE_WEB_SECRET,
	HANHTRINH_WEB_URL,
	HANHTRINH_WEB_CLIENT_SECRET: HANHTRINH_WEB_SECRET,
	SCRIBE_WEB_CLIENT_SECRET: SCRIBE_WEB_SECRET,
	SCRIBE_WEB_DEV_URL,
	SCRIBE_WEB_DEV_CLIENT_SECRET: SCRIBE_WEB_DEV_SECRET,
} as const;
