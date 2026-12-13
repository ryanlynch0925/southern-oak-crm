import { reviewToken } from '../features/estimates/reviewRoute';
import { createClient } from '@supabase/supabase-js';

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
const supabasePublishableKey =
  import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY;

if (!supabaseUrl || !/^sb_publishable_[A-Za-z0-9_-]{20,}$/.test(supabasePublishableKey)) {
  throw new Error(
    'Check VITE_SUPABASE_URL and VITE_SUPABASE_PUBLISHABLE_KEY and rebuild.'
  );
}

export const supabase = createClient(
  supabaseUrl,
  supabasePublishableKey,
  {
    auth: {
      detectSessionInUrl: typeof window === 'undefined' || reviewToken(window.location) === null,
    },
  }
);
