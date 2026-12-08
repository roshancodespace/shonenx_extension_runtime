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
          { text: 'Installation', link: '/getting-started/installation' },
          { text: 'Flutter & Dart Requirements', link: '/getting-started/requirements' },
          { text: 'Platform Requirements', link: '/getting-started/platforms' },
          { text: 'Runtime & Java Setup', link: '/getting-started/java-setup' },
        ],
      },
      {
        text: 'Usage Guide',
        items: [
          { text: 'Initialization', link: '/guide/initialization' },
          { text: 'Engine Configuration', link: '/guide/engines' },
          { text: 'Discovery & Installation', link: '/guide/discovery' },
          { text: 'Extension Execution', link: '/guide/execution' },
          { text: 'Custom Engine Integration', link: '/guide/custom-engine' },
          { text: 'ShonenX Integration', link: '/guide/shonenx' },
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
