# Ghost Maps v0.2
Run setup.sql once in a fresh Supabase project SQL editor. Generate a single-use test code with:

```sql
insert into ghost_private.codes(code,adventure_id) values (upper(replace(gen_random_uuid()::text,'-','')),1) returning code;
```

Copy project URL and publishable (or legacy anon) key into config.js. Never use service_role or secret keys. Open index.html using a local web server (`python -m http.server 8000` in this folder) or deploy static files to Cloudflare. Redeem the generated code, answer age, shadow, shadow; test hints and resume after refresh. Each code creates one session; browser storage holds its bearer token. Generate a new code for each test. Do not clear storage before finishing. No cross-device recovery or multiplayer yet. Private tables are not exposed; RPC validates answers and updates scores. Production still requires rate limiting, admin permissions/UI, recovery, payment integration, and live security testing. Fictional demo only. SQL is not migration-safe for existing installations.
