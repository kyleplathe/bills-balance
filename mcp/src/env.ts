/** Runtime secrets. Set with `wrangler secret put`. They are not Wrangler bindings. */
export interface Env {
  SUPABASE_URL: string
  SUPABASE_ANON_KEY: string
  SUPABASE_JWT_SECRET: string
}
