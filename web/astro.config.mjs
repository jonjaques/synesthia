// @ts-check
import { defineConfig, fontProviders } from "astro/config";
import sitemap from "@astrojs/sitemap";
import tailwindcss from "@tailwindcss/vite";

// https://astro.build/config
export default defineConfig({
  // The production domain. Canonical URLs, Open Graph tags, the JSON-LD graph
  // and the sitemap are all derived from this, so it has to be right before a
  // deploy — it is not inferred from where the build ends up.
  site: "https://synesthia.app",
  integrations: [
    sitemap({
      // Three URLs, and the landing page is the one that matters. Left to
      // itself the sitemap emits neither hint at all; this at least says which
      // page is the site and which two are reference material behind it.
      changefreq: "monthly",
      priority: 0.5,
      serialize(item) {
        if (new URL(item.url).pathname === "/") item.priority = 1;
        return item;
      },
    }),
  ],
  vite: {
    plugins: [tailwindcss()],
  },
  fonts: [
    {
      // Display face. Bonjour Monde drew it for Synesthésies, an art center
      // near Paris, and it is as wide and odd as a visualizer's name may be.
      // One weight, because nothing on the site asks for another.
      provider: fontProviders.google(),
      name: "Syne",
      cssVariable: "--font-syne",
      weights: [700],
      styles: ["normal"],
      subsets: ["latin"],
      fallbacks: ["Helvetica Neue", "Helvetica", "sans-serif"],
    },
    {
      provider: fontProviders.google(),
      name: "IBM Plex Sans",
      cssVariable: "--font-plex",
      weights: [400, 600],
      styles: ["normal"],
      subsets: ["latin"],
      fallbacks: ["Helvetica Neue", "sans-serif"],
    },
  ],
});
