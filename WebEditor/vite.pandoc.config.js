import { defineConfig } from 'vite'

// The pandoc worker, with the pandoc-wasm wrapper and its WASI shim, as one
// module. pandoc/build.sh copies pandoc.wasm itself.
export default defineConfig({
  build: {
    target: 'es2022',
    lib: {
      entry: 'pandoc/worker.js',
      formats: ['es'],
      fileName: () => 'worker.js',
    },
  },
})
