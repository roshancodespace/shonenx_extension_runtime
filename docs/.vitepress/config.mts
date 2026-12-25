import { defineConfig } from 'vitepress'

export default defineConfig({
  base: '/shonenx_extension_runtime/',
  title: 'ShonenX Extension Runtime',
  description: 'Modular multi-engine Flutter extension runtime',
  themeConfig: {
    nav: [
      { text: 'Guide', link: '/getting-started/installation' },
      { text: 'API', link: '/api/reference' },
    ],
    sidebar: [
      {
        text: 'Getting Started',
        items: [
          { text: 'Overview', link: '/architecture' },
          { text: 'Quick Start', link: '/getting-started/installation' },
          { text: 'Runtime Setup', link: '/getting-started/java-setup' },
          { text: 'Platforms', link: '/getting-started/platforms' },
        ],
      },
      {
        text: 'Guide',
        items: [
          { text: 'Initialization', link: '/guide/initialization' },
          { text: 'Discovery & Install', link: '/guide/discovery' },
          { text: 'Execution', link: '/guide/execution' },
          { text: 'Custom Engines', link: '/guide/custom-engine' },
        ],
      },
      {
        text: 'Engines',
        collapsed: true,
        items: [
          { text: 'Aniyomi', link: '/engines/aniyomi' },
          { text: 'Mihon / Tachiyomi', link: '/engines/mihon' },
          { text: 'Kotatsu', link: '/engines/kotatsu' },
          { text: 'CloudStream', link: '/engines/cloudstream' },
          { text: 'Stremio', link: '/engines/stremio' },
          { text: 'Nuvio', link: '/engines/nuvio' },
        ],
      },
      {
        text: 'Reference',
        items: [
          { text: 'API', link: '/api/reference' },
          { text: 'Troubleshooting', link: '/troubleshooting' },
        ],
      },
    ],
  },
})
