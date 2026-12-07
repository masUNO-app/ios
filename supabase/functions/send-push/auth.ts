// Who may drain the outbox: only a caller holding one of this project's secret keys.
//
// Supabase's new secret keys (`sb_secret_…`) aren't JWTs, so they travel on the `apikey` header and
// the gateway's `verify_jwt` is off for this function (config.toml). This check is the only gate.

const textEncoder = new TextEncoder();

/**
 * The keys a caller may present: every value in `SUPABASE_SECRET_KEYS` (a JSON object of named
 * secret keys, `{"default": "sb_secret_…"}`) and `SUPABASE_SERVICE_ROLE_KEY`, which the platform now
 * also fills with the default secret key. Blank or unparsable values are ignored.
 *
 * - Parameters:
 *   - secretKeysJson: the function's `SUPABASE_SECRET_KEYS`, or undefined.
 *   - serviceRoleKey: the function's `SUPABASE_SERVICE_ROLE_KEY`, or undefined.
 * - Returns: the distinct non-empty keys.
 */
export function acceptedKeys(secretKeysJson: string | undefined, serviceRoleKey: string | undefined): string[] {
    const keys = new Set<string>();
    if (secretKeysJson) {
        try {
            const parsed: unknown = JSON.parse(secretKeysJson);
            if (parsed && typeof parsed === "object") {
                for (const value of Object.values(parsed)) {
                    if (typeof value === "string" && value.trim() !== "") keys.add(value);
                }
            }
        } catch {
            // Not JSON: fall back to SUPABASE_SERVICE_ROLE_KEY alone.
        }
    }
    if (serviceRoleKey && serviceRoleKey.trim() !== "") keys.add(serviceRoleKey);
    return [...keys];
}

/**
 * Whether the request's `apikey` header is exactly one of `accepted`. SHA-256 digests are compared
 * against every key, with no early exit, so how long it takes says nothing about any key.
 *
 * - Parameters:
 *   - apikey: the request's `apikey` header, or null.
 *   - accepted: the keys from `acceptedKeys`.
 * - Returns: true only for an exact match with a non-empty key.
 */
export async function apiKeyMatches(apikey: string | null, accepted: string[]): Promise<boolean> {
    const given = (apikey ?? "").trim();
    if (given === "" || accepted.length === 0) return false;
    const givenDigest = await digest(given);
    let matched = 0;
    for (const key of accepted) {
        const wanted = await digest(key);
        let difference = 0;
        for (let index = 0; index < wanted.length; index += 1) difference |= givenDigest[index] ^ wanted[index];
        matched |= difference === 0 ? 1 : 0;
    }
    return matched === 1;
}

async function digest(text: string): Promise<Uint8Array> {
    return new Uint8Array(await crypto.subtle.digest("SHA-256", textEncoder.encode(text)));
}
