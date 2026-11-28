import { defineConfig } from 'vite';

const port = Number(process.env.FIREWATCH_PORT || 8765);
const backend = 'http://127.0.0.1:' + port;

export default defineConfig({
  server: {
    proxy: {
      '/ws': {target: backend, ws: true},
      '/api': {target: backend, changeOrigin: false},
      '/health': backend,
    },
  },
});
