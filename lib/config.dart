/// Supabase connection settings.
///
/// The publishable key is public by design (it ships inside the app and
/// only grants the access the database RPC functions deliberately
/// expose), so it is embedded here as a constant. It can be overridden
/// at build time with --dart-define for other environments.
const String kSupabaseUrl = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: 'https://mtovtqekckdfgwgbbylr.supabase.co',
);

const String kSupabasePublishableKey = String.fromEnvironment(
  'SUPABASE_PUBLISHABLE_KEY',
  defaultValue: 'sb_publishable_OMdb3pLQEWk7SkRZ-zqIeg_pS4wjelR',
);
