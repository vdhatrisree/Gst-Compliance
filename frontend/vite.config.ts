import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  // Load VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY from repo root .env
  // (Vite only exposes VITE_* vars; SUPABASE_SERVICE_ROLE_KEY is never bundled)
  envDir: '..',
  server: {
    port: 5173,
  },
});

