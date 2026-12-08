# Capítulo

Seguimiento de las series de un grupo de Telegram con temas (antes "series-tracker").

Web para ver, por cada tema del grupo de Telegram: nombre, temporadas que hay en el grupo,
estado en TMDB (en emisión / renovada / finalizada / cancelada) y qué temporadas te faltan.

## Cómo funciona

1. `parse_export.py` lee el export JSON de Telegram → `data/group.json` (temporadas por tema).
2. `tmdb_sync.py` busca cada serie en TMDB → `docs/catalog.json`.
3. `docs/index.html` es la web (estática). GitHub Actions repite el paso 2 cada día.

## Puesta en marcha (una vez)

1. Crea un repositorio en GitHub y sube esta carpeta.
2. **Settings → Secrets and variables → Actions → New secret**: `TMDB_API_KEY` = tu clave (vale la v3 o el token v4).
3. **Settings → Pages**: Source = *Deploy from a branch*, rama `main`, carpeta `/docs`.
4. **Actions → Actualizar catálogo → Run workflow**. En un minuto tienes `https://TU_USUARIO.github.io/TU_REPO/`.

Desde ahí se actualiza solo cada día, no depende de tu PC.

## Actualizar los datos del grupo

Cuando quieras refrescar lo que hay en el grupo (series nuevas, temporadas añadidas):

    python parse_export.py result.json      # genera data/group.json
    git add data/group.json && git commit -m "Datos del grupo" && git push

El push lanza el workflow y la web se actualiza sola. (No subas `result.json`, pesa varios MB.)

## Corregir fichas y clasificación

**Desde la app (recomendado):** en el detalle de una serie, "La ficha es correcta" o "Elegir otra". Si en Ajustes → GitHub
pones un token (fine-grained, solo este repo, permiso *Contents: Read and write*), la app guarda la ficha en
`overrides.json` y la web se actualiza sola. Sin token, la corrección solo vive en el iPhone.

**A mano:**

La búsqueda en TMDB es automática. Las coincidencias dudosas salen con la etiqueta **Revisar ficha**.
Para corregir una, abre `overrides.json` y añade el id del tema (el botón *Copiar override* de la web
ya te da la línea) con el id de TMDB correcto:

    "7489": {"tmdb_id": 12345}

También sirve para `"ignore": true` (ocultar un tema) o `"kind": "pelicula"` / `"serie"`
(si el parser clasifica mal un tema).

## Temas ignorados y series ordenadas por TVDB

- El parser ignora los temas `☁` (vertedero) y `ℹ️ Índice`. Para ocultar otro, ponlo en `overrides.json`: `"ID_TEMA": {"ignore": true}`.
- Una serie se marca como **ordenada por TVDB** si "TVDB" aparece en el título del tema o en algún mensaje de texto del tema.
  También se puede forzar a mano: `"ID_TEMA": {"order": "tvdb"}`.
- En esas series el **estado** (finalizada, renovada…) sigue viniendo de TMDB, pero no se comparan temporadas
  (la numeración de TVDB puede diferir) y se muestra el enlace a TVDB para comprobarlo.

## Cómo se decide el estado

| Estado | Criterio (sobre la ficha de TMDB) |
|---|---|
| Finalizada | TMDB marca *Ended* |
| Cancelada | TMDB marca *Canceled* |
| En emisión | hay un próximo episodio dentro de la temporada en curso |
| Renovada | hay una temporada futura anunciada (con o sin fecha de estreno) |
| Sin confirmar | sigue *Returning Series* pero TMDB no tiene nada anunciado |

"Faltan" = temporadas ya emitidas según TMDB que no están en el grupo.

## Privacidad

GitHub Pages es público si el repo es gratuito. La web solo muestra nombres de series, temporadas y
tamaños (no archivos ni enlaces), pero si prefieres que no sea público, dímelo y se pasa a Cloudflare Pages con acceso restringido.

## Pruebas

    python tests/test_sync.py     # sin red, simula TMDB
