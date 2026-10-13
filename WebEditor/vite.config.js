import { defineConfig } from 'vite'

export default defineConfig({
  define: {
    'process.env.NODE_ENV': JSON.stringify('production'),
  },
  build: {
    target: 'es2022',
    lib: {
      entry: 'src/main.js',
      name: 'DiagramStudioEditor',
      formats: ['iife'],
      fileName: () => 'milkdown.js',
      cssFileName: 'milkdown',
    },
    rollupOptions: { output: { inlineDynamicImports: true } },
    assetsInlineLimit: 10_000_000,
  },
})
