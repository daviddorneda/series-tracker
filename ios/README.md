# Capítulo — app iOS (SwiftUI)

Versión 0.1 (tanda 1): app nativa que muestra el mismo catálogo que la web, **sin servidor**.

- Lleva incluida una copia de `data/group.json` (el export del grupo ya procesado).
- Consulta TMDB directamente desde el iPhone con tu clave (se guarda en el propio iPhone) y cachea el resultado.
- Se actualiza sola al abrirla (si han pasado más de 12 h) y al tirar de la lista hacia abajo.
- Si una ficha de TMDB es incorrecta: detalle de la serie → "¿Ficha equivocada? Elegir otra". Si es correcta: "La ficha es correcta".
- Opcional: con un token de GitHub en Ajustes, las fichas que confirmes o cambies se envían a `overrides.json` y la web las usa también.
- Logo: `branding/logo.svg` (la pila de temporadas con el play). El icono 1024 se regenera desde ahí.

## Compilar e instalar

1. Sube el repo a GitHub (el mismo de la web).
2. **Actions → "Compilar iOS (IPA sin firmar)" → Run workflow.** Tarda unos minutos.
3. Descarga el artefacto `SeriesGrupo-ipa`, descomprímelo y obtendrás `SeriesGrupo.ipa`.
4. Fírmala e instálala con tu herramienta de siempre.
5. Abre la app → pestaña **Ajustes** → pega tu clave de TMDB.

Si falla la compilación, el workflow sube el artefacto `build-log`; pásamelo y lo corrijo.

## Hoja de ruta

- **Tanda 2**: leer el grupo directamente con tu cuenta de Telegram (TDLib) y detectar temporadas y episodios nuevos sin exports.
- **Tanda 3**: pestaña "Novedades" (qué se añadió y cuándo) y avisos locales.
- **Tanda 4**: widget de próximos estrenos.
- Más adelante: mover la lectura a un servicio siempre encendido (Mac mini) y que la app solo consulte.

## Notas

- Bundle id: `app.seriesgrupo.personal` (cámbialo en `project.yml` si lo necesitas).
- La clave de TMDB se guarda en los ajustes de la app (no en el llavero) para que sobreviva a reinstalaciones con otro certificado.
