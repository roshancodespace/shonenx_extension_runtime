import { defineConfig } from 'vitepress'

export default defineConfig({
  base: '/shonenx_extension_runtime/',
  title: 'ShonenX Extension Runtime',
  description: 'Modular multi-engine Flutter extension runtime',
  themeConfig: {
    nav: [
      { text: 'Guide', link: '/getting-started/installation' },
      { text: 'Engines', link: '/engines/aniyomi' },
      { text: 'API Reference', link: '/api/reference' },
    ],
    sidebar: [
      {
        text: 'Overview',
        items: [
          { text: 'Introduction', link: '/' },
          { text: 'Features & Supported Engines', link: '/features' },
          { text: 'Architecture Overview', link: '/architecture' },
        ],
      },
      {
        text: 'Getting Started',
        items: [
          { text: 'Quick Start & Installation', link: '/getting-started/installation' },
          { text: 'Runtime & Bridge Setup', link: '/getting-started/java-setup' },
          { text: 'Platform Requirements', link: '/getting-started/platforms' },
        ],
      },
      {
        text: 'Usage Guide',
        items: [
          { text: 'Initialization & Config', link: '/guide/initialization' },
          { text: 'Repos, Discovery & Install', link: '/guide/discovery' },
          { text: 'Executing Extensions', link: '/guide/execution' },
          { text: 'Custom Engine Integration', link: '/guide/custom-engine' },
        ],
      },
      {
        text: 'Engines',
        items: [
          { text: 'Aniyomi', link: '/engines/aniyomi' },
          { text: 'Mihon / Tachiyomi', link: '/engines/mihon' },
          { text: 'Kotatsu', link: '/engines/kotatsu' },
          { text: 'CloudStream', link: '/engines/cloudstream' },
        ],
      },
      {
        text: 'Reference',
        items: [
          { text: 'API Reference', link: '/api/reference' },
          { text: 'Troubleshooting', link: '/troubleshooting' },
          { text: 'Migration from Anymex Bridge', link: '/migration' },
        ],
      },
    ],
  },
})
