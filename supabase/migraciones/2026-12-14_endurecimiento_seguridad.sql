-- APLICADA en producción (proyecto BIRRABAR) el 2026-12-14 como migración
-- "endurecimiento_seguridad_2026_12". Se guarda aquí para que quede registrada.
-- Verificada con un usuario simulado dentro de una transacción deshecha:
-- la app sigue creando bares, precios y notas y sumando puntos; los abusos quedan bloqueados.

-- 1. Tabla heredada "usuarios" (vacía, no la usa la app): sin RLS y escribible por cualquiera
alter table public.usuarios enable row level security;
revoke all on public.usuarios from anon, authenticated;

-- 2. Nadie sin sesión escribe; TRUNCATE nunca
revoke insert, update, delete, truncate on public.bares, public.resenas, public.notas, public.perfiles, public.admins from anon;
revoke truncate on public.bares, public.resenas, public.notas, public.perfiles from authenticated;
revoke insert, update, delete, truncate on public.admins from authenticated;
revoke delete on public.perfiles from authenticated;

-- 3. Solo las columnas que escribe la app (impide falsear fecha, xp_ganado, bloqueado, precio_oficial...)
revoke insert, update on public.resenas from authenticated;
grant insert (id_bar, formato, precio, marca, tapa, terraza, servicio, user_id) on public.resenas to authenticated;

revoke insert, update on public.bares from authenticated;
grant insert (nombre, latitud, longitud) on public.bares to authenticated;

revoke insert, update on public.notas from authenticated;
grant insert (id_bar, user_id, texto) on public.notas to authenticated;

-- 4. Funciones: admin_* solo con sesión; las de trigger no se pueden llamar por la API
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as firma, p.proname
           from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public'
             and (p.proname like 'admin\_%' or p.proname in ('aviso_cuenta','aviso_nota','aviso_resena','dar_xp_por_resena','limitar_notas'))
  loop
    execute format('revoke execute on function %s from public, anon', f.firma);
    if f.proname like 'admin\_%' then
      execute format('grant execute on function %s to authenticated', f.firma);
    else
      execute format('revoke execute on function %s from authenticated', f.firma);
    end if;
  end loop;
end $$;
alter function public.nivel_para_xp(integer) set search_path = '';

-- 5. Validación en el servidor (NOT VALID: los datos actuales ya cumplen, comprobado)
alter table public.resenas drop constraint if exists resenas_precio_rango;
alter table public.resenas add constraint resenas_precio_rango check (precio between 0.5 and 15) not valid;
alter table public.resenas drop constraint if exists resenas_formato_valido;
alter table public.resenas add constraint resenas_formato_valido check (formato in ('Caña','Doble','Botellín','Tercio','Jarra')) not valid;
alter table public.resenas drop constraint if exists resenas_tapa_valida;
alter table public.resenas add constraint resenas_tapa_valida check (tapa in ('No','Simple','Contundente')) not valid;
alter table public.resenas drop constraint if exists resenas_marca_largo;
alter table public.resenas add constraint resenas_marca_largo check (char_length(marca) between 1 and 40) not valid;
alter table public.bares drop constraint if exists bares_nombre_largo;
alter table public.bares add constraint bares_nombre_largo check (char_length(btrim(nombre)) between 2 and 60) not valid;
alter table public.bares drop constraint if exists bares_coordenadas;
alter table public.bares add constraint bares_coordenadas check (latitud between -90 and 90 and longitud between -180 and 180) not valid;
alter table public.perfiles drop constraint if exists perfiles_nombre_largo;
alter table public.perfiles add constraint perfiles_nombre_largo check (char_length(btrim(nombre)) between 2 and 40) not valid;
alter table public.perfiles drop constraint if exists perfiles_avatar_google;
alter table public.perfiles add constraint perfiles_avatar_google
  check (avatar_url is null or avatar_url = '' or avatar_url ~ '^https://[a-z0-9-]+\.googleusercontent\.com/') not valid;
