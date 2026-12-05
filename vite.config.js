import {readFileSync,readdirSync} from 'node:fs';
import {join} from 'node:path';
import { defineConfig } from 'vite';

export default defineConfig({

  base: './',
  publicDir: false,
  plugins: [{
    name:'contracts-hosted-assets',
    generateBundle() {
      const add = name => this.emitFile({type:'asset',fileName:name,source:readFileSync(join('public',name))});
      for (const name of ['manifest.webmanifest','icon-128.png','favicon.ico','icon-192.png','icon-512.png','icon-maskable-512.png']) add(name);
      for (const folder of ['cmaps','standard_fonts','wasm','iccs']) {
        const dir=join('node_modules/pdfjs-dist',folder);
        for (const name of readdirSync(dir)) {
          if(name.startsWith('quickjs-')) continue;
          this.emitFile({type:'asset',fileName:'pdfjs/'+folder+'/'+name,source:readFileSync(join(dir,name))});
        }
      }
      for (const folder of ['legal']) for (const name of readdirSync(join('public',folder))) add(folder+'/'+name);
    },
  }],

  build: { rollupOptions:{input:['index.html','native.html','webos/lease-reviews.js','webos/team-books.js','webos/employment-pdf.js'],preserveEntrySignatures:'strict',output:{entryFileNames:chunk=>['lease-reviews','team-books','employment-pdf'].includes(chunk.name)?chunk.name+'.mjs':'assets/[name]-[hash].js'}},target: 'es2022', cssTarget: 'safari15' },
  test: {
    environment: 'node',
    include: ['tests/**/*.test.js'],
  },
});
