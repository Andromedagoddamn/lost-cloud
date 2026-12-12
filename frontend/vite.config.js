import { gzipSync } from 'node:zlib';
import { defineConfig } from 'vite';

export default defineConfig({
  plugins: [
    {
      name: 'precompress-assets',
      apply: 'build',
      enforce: 'post',
      generateBundle(_, bundle) {
        for (const [fileName, asset] of Object.entries(bundle)) {
          if (!/\.(js|css)$/.test(fileName)) continue;
          this.emitFile({
            type: 'asset',
            fileName: fileName + '.gz',
            source: gzipSync(asset.type === 'chunk' ? asset.code : asset.source, { level: 9 }),
          });
        }
      },
    },
  ],
});
