import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  // Load VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY from repo root .env
  // (Vite only exposes VITE_* vars; SUPABASE_SERVICE_ROLE_KEY is never bundled)
  envDir: '..',
  server: {
    host: true,
    port: 5173,
    proxy: {
      '/abe-api': {
        target: 'http://127.0.0.1:8000',
        changeOrigin: true,
        rewrite: (path) => path.replace(/^\/abe-api/, ''),
      },
      '/ai-api': {
        target: 'http://127.0.0.1:8001',
        changeOrigin: true,
        rewrite: (path) => path.replace(/^\/ai-api/, ''),
      },
    },
  },
});
