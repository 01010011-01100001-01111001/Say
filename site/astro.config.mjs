import { defineConfig } from 'astro/config';

export default defineConfig({
  site: 'https://01010011-01100001-01111001.github.io',
  base: '/Say',
  trailingSlash: 'always',
  markdown: {
    shikiConfig: {
      theme: 'github-dark-default',
      wrap: false,
    },
  },
  image: {
    service: {
      entrypoint: 'astro/assets/services/noop',
    },
  },
  vite: {
    server: {
      fs: {
        allow: ['..'],
      },
    },
  },
});
