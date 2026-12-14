-- APLICADA en producción el 2026-12-14 como migración "ntfy_tema_nuevo_2026_12".
-- Cambia el tema de ntfy.sh de los avisos al móvil del administrador por uno aleatorio nuevo.
-- El nombre del tema NO se guarda en el repositorio (cualquiera que lo conozca puede leer y enviar avisos):
-- está solo en la función public.avisar_movil de la base de datos.
-- create or replace function public.avisar_movil(...) ... 'topic', '<tema secreto>' ...
revoke execute on function public.avisar_movil(text, text, text, text) from public, anon, authenticated;
