-- Endurecimiento de seguridad de la base de datos (auditoría 2026-12-14).
-- YA APLICADO en producción: la versión exacta que se ejecutó está en
-- supabase/migraciones/2026-12-14_endurecimiento_seguridad.sql (más completa que la PARTE 2 de aquí).
-- La PARTE 1 sigue sirviendo para revisar permisos y políticas en el futuro.
--
-- PARTE 1: comprobaciones de solo lectura. Ejecútalas primero y revisa el resultado.
-- PARTE 2: cambios. Todas las restricciones son NOT VALID: no se comprueban sobre las filas
--          que ya existen (se verificó el 2026-12-14 que todas las cumplen), solo sobre las nuevas
--          o las que se modifiquen.

---------------------------------------------------------------------------
-- PARTE 1. AUDITORÍA (solo lectura)
---------------------------------------------------------------------------

-- 1a. Tablas del esquema public SIN Row Level Security (debería salir vacío)
select relname as tabla_sin_rls
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity;

-- 1b. Todas las políticas RLS. Revisa especialmente:
--   * resenas / bares INSERT: with_check debe exigir user_id = auth.uid() (que nadie publique a nombre de otro)
--   * perfiles UPDATE: que nadie pueda cambiarse xp / nivel / racha a mano
--   * ninguna política UPDATE/DELETE "using (true)" para authenticated o anon
select tablename, policyname, cmd, roles, qual as using_, with_check
from pg_policies where schemaname = 'public' order by tablename, cmd;

-- 1c. Permisos de escritura que tiene el rol anónimo (tras la PARTE 2 debería salir vacío)
select table_name, privilege_type
from information_schema.role_table_grants
where grantee = 'anon' and table_schema = 'public'
  and privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')
order by 1, 2;

-- 1d. Funciones SECURITY DEFINER: todas deben fijar search_path y comprobar permisos
select p.proname, p.proconfig as config, has_function_privilege('anon', p.oid, 'execute') as anon_puede
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosecdef
order by 1;

---------------------------------------------------------------------------
-- PARTE 2. CAMBIOS
---------------------------------------------------------------------------

-- 2a. El visitante anónimo solo lee. La app exige iniciar sesión para escribir,
--     así que quitarle INSERT/UPDATE/DELETE al rol anon no cambia nada para la gente.
--     (Hoy anon tiene permiso de tabla para UPDATE/DELETE en bares, resenas y notas;
--     solo le frena RLS. Con esto hay dos barreras en lugar de una.)
revoke insert, update, delete, truncate on public.bares, public.resenas, public.notas, public.perfiles from anon;
revoke insert, update, delete, truncate on public.admins from anon, authenticated;

-- 2b. Funciones de administración: que no se puedan ni llamar sin sesión.
--     Ya comprueban es_admin() por dentro; esto es una segunda barrera.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as firma
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'admin\_%'
  loop
    execute format('revoke execute on function %s from public, anon', f.firma);
    execute format('grant execute on function %s to authenticated', f.firma);
  end loop;
end $$;

-- 2c. Validación en el servidor (la app ya valida, pero cualquiera puede llamar a la API directamente)
alter table public.resenas drop constraint if exists resenas_precio_rango;
alter table public.resenas add constraint resenas_precio_rango check (precio between 0.5 and 15) not valid;

alter table public.resenas drop constraint if exists resenas_formato_valido;
alter table public.resenas add constraint resenas_formato_valido
  check (formato in ('Caña', 'Doble', 'Botellín', 'Tercio', 'Jarra')) not valid;

alter table public.resenas drop constraint if exists resenas_tapa_valida;
alter table public.resenas add constraint resenas_tapa_valida check (tapa in ('No', 'Simple', 'Contundente')) not valid;

alter table public.resenas drop constraint if exists resenas_marca_largo;
alter table public.resenas add constraint resenas_marca_largo check (char_length(marca) between 1 and 40) not valid;

alter table public.bares drop constraint if exists bares_nombre_largo;
alter table public.bares add constraint bares_nombre_largo check (char_length(btrim(nombre)) between 2 and 60) not valid;

alter table public.bares drop constraint if exists bares_coordenadas;
alter table public.bares add constraint bares_coordenadas
  check (latitud between -90 and 90 and longitud between -180 and 180) not valid;

alter table public.perfiles drop constraint if exists perfiles_nombre_largo;
alter table public.perfiles add constraint perfiles_nombre_largo check (char_length(btrim(nombre)) between 2 and 40) not valid;

-- Fotos de perfil: solo vacías o de Google (evita imágenes de rastreo o inapropiadas puestas a mano)
alter table public.perfiles drop constraint if exists perfiles_avatar_google;
alter table public.perfiles add constraint perfiles_avatar_google
  check (avatar_url is null or avatar_url = '' or avatar_url ~ '^https://[a-z0-9-]+\.googleusercontent\.com/') not valid;

-- 2d. (OPCIONAL, revisar antes) Que nadie pueda subirse los puntos a mano.
-- Solo si la consulta 1b muestra que authenticated puede hacer UPDATE en perfiles
-- Y los puntos los pone una función/trigger SECURITY DEFINER (si el trigger no es
-- SECURITY DEFINER, esto rompería el sumar XP al añadir precios).
-- (La app no hace UPDATE directo sobre perfiles: solo INSERT al crear el perfil.)
-- revoke update on public.perfiles from authenticated;
-- grant update (nombre, avatar_url) on public.perfiles to authenticated;
