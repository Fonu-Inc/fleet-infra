# Map tiles

`maps-deployment` serves the basemap for the web and mobile apps through Kong at `/maps`:

- `/maps/styles/dark/{z}/{x}/{y}[@2x].png`, used by mobile
- `/maps/styles/light/{z}/{x}/{y}[@2x].png`, used by web

The tiles are a Nigeria cut of the latest v4 Protomaps daily build. The pod's init container
fetches them again on each `maps-refresh` rollout restart, every Sunday at 02:00 UTC. The only
required credit is "© OpenStreetMap", per the ODbL.

`style-dark.json` and `style-light.json` are generated from `@protomaps/basemaps@5.7.2` and
minified so the ConfigMap stays under the 256 KB last-applied annotation limit. Pin the
package to whatever version matches the tiles' major version. To regenerate:

```js
// npm i @protomaps/basemaps@5.7.2, then: node gen.mjs
import { writeFileSync } from 'node:fs';
import { layers, namedFlavor } from '@protomaps/basemaps';
for (const flavor of ['dark', 'light']) {
  writeFileSync(`style-${flavor}.json`, JSON.stringify({
    version: 8,
    name: `fleetpro-${flavor}`,
    glyphs: '{fontstack}/{range}.pbf',
    sprite: flavor,
    sources: { protomaps: { type: 'vector', url: 'pmtiles://{protomaps}', attribution: '© OpenStreetMap' } },
    layers: layers('protomaps', namedFlavor(flavor), { lang: 'en' }),
  }) + '\n');
}
```

The fonts (Noto Sans Regular, Medium and Italic) and the v4 sprites come from
`protomaps/basemaps-assets` at the commit pinned in the deployment.
