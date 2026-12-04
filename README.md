# Bus Compostela

Web **no oficial** con los tiempos en tiempo real de los autobuses urbanos de Santiago de Compostela,
con diseño Material 3 Expressive y mapa de OpenStreetMap con todas las paradas.

Funciona sobre Cloudflare Workers: el Worker sirve la web y expone una pequeña API REST con caché
encima de la API interna de la app MáisBus (TUSSA).

> No está desarrollada ni respaldada por TUSSA ni por el Concello de Santiago. La API de origen es
> interna y puede cambiar sin aviso.

## Qué incluye

| Carpeta | Contenido |
|---|---|
| `public/` | La web: `index.html`, `css/app.css`, `js/app.js`, `sw.js` y `manifest.webmanifest` |
| `src/worker.js` | Worker: sirve la web y el proxy `/api/*` con caché en el edge |
| `python/maisbus.py` | Cliente Python sin dependencias (librería + CLI) |
| `docs/API.md` | Documentación de la API original de TUSSA |

## API del Worker

Solo lectura, con CORS abierto. `GET /api` devuelve la lista de rutas.

| Ruta | Descripción | Caché |
|---|---|---|
| `GET /api/paradas` | Todas las paradas con coordenadas y líneas | 1 día |
| `GET /api/paradas/{id}` | Parada y próximos pasos en tiempo real | 15 s |
| `GET /api/paradas/buscar?q=texto` | Buscar paradas por nombre | 1 h |
| `GET /api/cerca?lat=..&lon=..` | Paradas cercanas con distancia | 5 min |
| `GET /api/lineas` | Líneas | 1 h |
| `GET /api/lineas/{id}?lang=es\|gl\|en` | Ficha y horarios de una línea | 1 h |
| `GET /api/lineas/{id}/trayectos` | Trayectos de una línea | 1 día |
| `GET /api/lineas/{id}/parada/{idParada}` | Próximo paso de una línea en una parada | 15 s |
| `GET /api/trayectos/{id}/paradas` | Paradas de un trayecto | 1 día |
| `GET /api/incidencias?lang=es` | Avisos del servicio | 5 min |
| `GET /api/lugares-interes` | Puntos de interés | 1 día |
| `GET /api/estado` | Si TUSSA responde, y el aviso fijo `AVISO_RED` | 5 min |

### Cambio a Stela (A/BUS)

- Todo lo específico de TUSSA está en `src/tussa.js`. Para la red nueva basta con otro módulo con la misma
  forma (`id`, `name`, `source`, `upstream`, `resolve`) y cambiar el import en `src/worker.js`.
- La app consulta `/api/estado` al abrirse y cada 10 min: si TUSSA deja de devolver paradas, muestra un aviso.
- Para avisar a todos sin publicar otra APK, pon un texto en `vars.AVISO_RED` de `wrangler.jsonc` y haz `npm run deploy`.
- `.github/workflows/vigilar-stela.yml` revisa stela.gal y tussa.gal cada día y abre un issue si aparece app, API o GTFS.

## Desarrollo

```bash
npm install
npm run dev      # http://localhost:8787
npm run deploy   # publica en Cloudflare Workers
```

La web también funciona abriendo `public/index.html` directamente: en ese caso llama a la API de TUSSA
sin pasar por el Worker.

## App Android

La carpeta `android/` es un proyecto [Capacitor](https://capacitorjs.com) que empaqueta la misma web
dentro de una APK (`app.buscompostela.santiago`). Dentro de la app, todas las peticiones van al Worker
(`https://bus-compostela.lucasquintas237.workers.dev/api`).

```bash
npm run android:build
# APK en android/app/build/outputs/apk/debug/app-debug.apk
```

Requiere JDK 21 (por ejemplo el de Android Studio) y el Android SDK. En Windows, si la ruta del proyecto
es muy larga, compila desde una unidad corta (`subst B: <ruta>`) para evitar el límite de 260 caracteres.
Los iconos se generan desde `assets/` con `npx capacitor-assets generate --android`.

## Créditos

- Datos: API de la app MáisBus (TUSSA).
- Mapa: © colaboradores de [OpenStreetMap](https://www.openstreetmap.org/copyright), con [Leaflet](https://leafletjs.com).
