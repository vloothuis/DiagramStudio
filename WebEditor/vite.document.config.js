import { defineConfig } from 'vite'

// The document renderer runs in JavaScriptCore, which has no DOM, so packages
// resolve to their builds without browser APIs.
export default defineConfig({
  define: {
    'process.env.NODE_ENV': JSON.stringify('production'),
  },
  resolve: { conditions: ['worker', 'module', 'production'] },
  build: {
    target: 'es2022',
    lib: {
      entry: 'src/document-html.js',
      name: 'DiagramStudioDocument',
      formats: ['iife'],
      fileName: () => 'document-html.js',
    },
  },
})
