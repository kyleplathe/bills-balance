function bytesToBase64Url(bytes: Uint8Array): string {
  let binary = ""
  for (const byte of bytes) binary += String.fromCharCode(byte)
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "")
}

export async function signUserJwt(secret: string, userId: string, issuer: string, ttlSeconds = 600): Promise<string> {
  const now = Math.floor(Date.now() / 1000)
  const header = bytesToBase64Url(new TextEncoder().encode(JSON.stringify({ alg: "HS256", typ: "JWT" })))
  const payload = bytesToBase64Url(
    new TextEncoder().encode(
      JSON.stringify({
        aud: "authenticated",
        role: "authenticated",
        iss: issuer,
        sub: userId,
        iat: now,
        exp: now + ttlSeconds,
      })
    )
  )
  const data = `${header}.${payload}`
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"]
  )
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(data))
  return `${data}.${bytesToBase64Url(new Uint8Array(signature))}`
}
