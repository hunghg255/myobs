// The documentation site: `npm install && npm run dev` in docs/. Pages stay
// plain Markdown that reads the same on GitHub.
import { defineConfig } from 'vitepress'

const repo = 'https://github.com/hunghg255/myobs'

const enSidebar = [
  {
    text: 'Introduction',
    items: [
      { text: 'Getting started', link: '/guide/getting-started' },
      { text: 'Going live', link: '/guide/streaming' },
      { text: 'Scenes and sources', link: '/guide/sources' },
      { text: 'Appearance', link: '/guide/appearance' },
      { text: 'Twitch, YouTube and chat', link: '/guide/accounts' },
      { text: 'Updates', link: '/guide/updates' },
      { text: 'Troubleshooting', link: '/guide/troubleshooting' },
    ],
  },
  {
    text: 'Inside myobs',
    items: [
      { text: 'Architecture', link: '/architecture' },
      { text: 'Porting status', link: '/PORTING' },
    ],
  },
]

const viSidebar = [
  {
    text: 'Giới thiệu',
    items: [
      { text: 'Bắt đầu', link: '/vi/guide/getting-started' },
      { text: 'Phát trực tiếp', link: '/vi/guide/streaming' },
      { text: 'Scene và nguồn', link: '/vi/guide/sources' },
      { text: 'Giao diện', link: '/vi/guide/appearance' },
      { text: 'Twitch, YouTube và chat', link: '/vi/guide/accounts' },
      { text: 'Cập nhật', link: '/vi/guide/updates' },
      { text: 'Xử lý sự cố', link: '/vi/guide/troubleshooting' },
    ],
  },
  {
    text: 'Bên trong myobs',
    items: [
      { text: 'Kiến trúc', link: '/vi/architecture' },
      { text: 'Tiến độ port', link: '/PORTING' },
    ],
  },
]

export default defineConfig({
  title: 'myobs',
  description: 'Go live everywhere at once: a streaming studio in Zig.',
  cleanUrls: true,
  lastUpdated: true,
  head: [['link', { rel: 'icon', type: 'image/svg+xml', href: '/logo.svg' }]],
  // README.md is the repository's front page; the site has its own.
  srcExclude: ['README.md'],
  themeConfig: {
    logo: '/logo.svg',
    socialLinks: [{ icon: 'github', link: repo }],
    search: { provider: 'local' },
    footer: {
      message: 'GPL-3.0 with Midulive\'s additional terms. Based on Midulive by midudev (https://github.com/midudev/midulive).',
    },
  },
  locales: {
    root: {
      label: 'English',
      lang: 'en',
      themeConfig: {
        nav: [
          { text: 'Guide', link: '/guide/getting-started' },
          { text: 'Architecture', link: '/architecture' },
          { text: 'Status', link: '/PORTING' },
        ],
        sidebar: enSidebar,
        editLink: { pattern: `${repo}/edit/main/docs/:path`, text: 'Edit this page on GitHub' },
      },
    },
    vi: {
      label: 'Tiếng Việt',
      lang: 'vi',
      link: '/vi/',
      title: 'myobs',
      description: 'Phát trực tiếp lên mọi nơi cùng lúc: studio livestream viết bằng Zig.',
      themeConfig: {
        nav: [
          { text: 'Hướng dẫn', link: '/vi/guide/getting-started' },
          { text: 'Kiến trúc', link: '/vi/architecture' },
          { text: 'Tiến độ', link: '/PORTING' },
        ],
        sidebar: viSidebar,
        outline: { label: 'Trên trang này' },
        docFooter: { prev: 'Trang trước', next: 'Trang sau' },
        lastUpdatedText: 'Cập nhật lần cuối',
        editLink: { pattern: `${repo}/edit/main/docs/:path`, text: 'Sửa trang này trên GitHub' },
      },
    },
  },
})
