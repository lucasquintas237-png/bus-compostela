# API no oficial de MáisBus (TUSSA, Santiago de Compostela)

Sacada del APK de MáisBus 2.1.2 (app Capacitor/Angular, `es.tussa.movilidad.maisbus`).
La API **no es pública ni está documentada**: puede cambiar sin aviso, sobre todo con el cambio de operador a Monbus.
Úsala con moderación (cachea las respuestas y no hagas sondeos agresivos).

- **Base URL:** `https://app.tussa.org/tussa/api`
- **Autenticación:** ninguna (sin cabeceras ni token)
- **Formato:** JSON en UTF-8. Si ves `Ã³` en lugar de `ó`, fuerza la decodificación como UTF-8.

## Endpoints probados (26/11/2026)

| Método | Ruta | Qué devuelve |
|---|---|---|
| GET | `/paradas/{idParada}` | Parada + líneas con `proximoPaso` y `minutosProximoPaso` (**tiempo real**) |
| GET | `/lineas/{idLinea}/parada/{idParada}` | Lo mismo, filtrado a una línea |
| POST | `/paradas/{lat}/{lon}` (body `{}`) | Paradas cercanas con `distancia` (m) y líneas que pasan |
| GET | `/lineas` | Todas las líneas: `id`, `sinoptico` (L1, LC6…), `nombre`, `empresa`, `incidencias`, `estilo` (color) |
| GET | `/lineas/{idLinea}?lang=es\|gl\|en` | Ficha de línea; `informacion` es HTML con horarios |
| POST | `/paradas` body `{"nombre": "..."}` | Buscar paradas por nombre (subcadena) |
| GET | `/lineas/{idLinea}/trayectos` | Trayectos de una línea: `id`, `nombre`, `sentido` |
| GET | `/trayectos/{idTrayecto}/paradas` | Paradas de un trayecto (el orden parece ser por id, no el del recorrido) |
| GET | `/incidencias?lang=es` | Incidencias: `titulo`, `descripcion` (HTML), `stamp` (ms epoch) |

Notas: si en una parada no hay pasos próximos, `lineas` viene vacío. Una parada inexistente devuelve HTTP 500.

| GET | `/lugares-interes` | Puntos de interés: `id`, `nombre`, `direccion`, `imagen`, `coordenadas` |
| POST | `/paradas` body `{"nombre": ""}` | Con nombre vacío devuelve **todas** las paradas (≈700) |

## Endpoints definidos pero sin uso en la app 2.1.2

Aparecen en el mapa de constantes del código, pero ninguna pantalla los llama:

| Método | Ruta | Resultado al probarlo |
|---|---|---|
| GET | `/horario/{a}/{b}` | Devuelve `[]` con todas las combinaciones probadas |
| POST | `/address/{lat}/{lon}` | Stub: devuelve las propias coordenadas como `street`/`locality` |
| POST | `/rutas/acciones/calcular` | HTTP 500 con body vacío (body desconocido) |
| GET | `/lugares-interes`, `/lugares-interes/{id}` | Puntos de interés |
| POST | `/address/{lat}/{lon}` | Geocodificación inversa |
| POST | `/rutas/acciones/calcular` | Planificador de rutas (body por confirmar) |
| — | `/dispositivos/...`, `/avisos/...`, `/notificaciones/...` | Registro de dispositivo y alertas push (no usar) |

## Cliente Python

`maisbus.py` (solo biblioteca estándar). Desde la terminal:

```
py maisbus.py parada 212
py maisbus.py cerca 42.9028 -8.5099 -n 5
py maisbus.py buscar Galeras
py maisbus.py lineas
py maisbus.py linea 26
py maisbus.py --json parada 212
```

Como librería: `from maisbus import MaisBus; MaisBus().parada(212)`.

## Ejemplo

```
GET https://app.tussa.org/tussa/api/paradas/212
```
```json
{
  "id": 212, "codigo": "212", "nombre": "Eslovenia (Decathlon)", "zona": "Pol. Costa Vella",
  "coordenadas": {"latitud": 42.9028299546784, "longitud": -8.5099732875824},
  "lineas": [
    {"id": 26, "sinoptico": "LC6", "nombre": "Amio / Paxonal / Hórreo / Fontiñas / Amio",
     "estilo": "#006666", "proximoPaso": "2026-11-26 17:39", "minutosProximoPaso": 10}
  ]
}
```
