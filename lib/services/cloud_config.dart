// Public client settings shared by auth, enrollment and both sync workers.
const cloudUrl = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: 'https://fviuwzfjaajlcpmucoct.supabase.co',
);
const cloudKey = String.fromEnvironment(
  'SUPABASE_PUBLISHABLE_KEY',
  defaultValue: String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_UeD1aXFZeJn18vaiQ54oUA_UqNwsMB5',
  ),
);
