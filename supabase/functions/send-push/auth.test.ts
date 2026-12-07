import assert from "node:assert/strict";
import test from "node:test";
import { acceptedKeys, apiKeyMatches } from "./auth.ts";

const key = "sb_secret_key-for-tests";
const other = "sb_secret_other-key-for-tests";

/** A JWT-shaped token whose payload claims service_role, with no valid signature. */
function forgedServiceRoleToken(): string {
    const encode = (value: object) => btoa(JSON.stringify(value)).replaceAll("=", "");
    return `${encode({ alg: "none" })}.${encode({ role: "service_role" })}.`;
}

test("the accepted keys are every secret key plus SUPABASE_SERVICE_ROLE_KEY, once each", () => {
    assert.deepEqual(acceptedKeys(JSON.stringify({ default: key, cron: other }), key), [key, other]);
    assert.deepEqual(acceptedKeys(undefined, key), [key]);
    assert.deepEqual(acceptedKeys("not json", key), [key]);
    assert.deepEqual(acceptedKeys(JSON.stringify({ default: "", blank: "  ", number: 7 }), undefined), []);
    assert.deepEqual(acceptedKeys(JSON.stringify(["sb_secret_in-an-array"]), undefined), ["sb_secret_in-an-array"]);
});

test("a secret key on the apikey header is let in", async () => {
    assert.equal(await apiKeyMatches(key, [key]), true);
    assert.equal(await apiKeyMatches(other, [key, other]), true);
    assert.equal(await apiKeyMatches(` ${key} `, [key]), true);
});

test("a token that only claims service_role is refused", async () => {
    assert.equal(await apiKeyMatches(forgedServiceRoleToken(), [key]), false);
});

test("a missing, empty or different key is refused", async () => {
    assert.equal(await apiKeyMatches(null, [key]), false);
    assert.equal(await apiKeyMatches("", [key]), false);
    assert.equal(await apiKeyMatches(`Bearer ${key}`, [key]), false);
    assert.equal(await apiKeyMatches(`${key}x`, [key]), false);
    assert.equal(await apiKeyMatches(key, []), false);
});
