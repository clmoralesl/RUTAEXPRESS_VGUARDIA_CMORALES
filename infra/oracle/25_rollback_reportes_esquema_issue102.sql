-- Script: 25_rollback_reportes_esquema_issue102.sql
-- Descripcion: elimina USER_REPORTES y sus tablas (issue #102).
-- Advertencia: desplegar antes la version anterior de ms-rutaexpress-reportes (H2) y detener el contenedor.
-- Los datos analiticos se pierden; se reconstruyen desde shipments.events (ultimos 7 dias).
WHENEVER SQLERROR EXIT FAILURE ROLLBACK;
SET SERVEROUTPUT ON;

DECLARE v_existe NUMBER := 0; v_sesiones NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v_existe FROM DBA_USERS WHERE username = 'USER_REPORTES';
    IF v_existe = 0 THEN
        DBMS_OUTPUT.PUT_LINE('[INFO] USER_REPORTES no existe; nada que revertir.');
        RETURN;
    END IF;
    SELECT COUNT(*) INTO v_sesiones FROM V$SESSION WHERE username = 'USER_REPORTES';
    IF v_sesiones > 0 THEN
        RAISE_APPLICATION_ERROR(-20031, 'Hay ' || v_sesiones || ' sesiones de USER_REPORTES: detener ms-rutaexpress-reportes.');
    END IF;
    EXECUTE IMMEDIATE 'DROP USER USER_REPORTES CASCADE';
END;
/

DECLARE v_existe NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v_existe FROM DBA_USERS WHERE username = 'USER_REPORTES';
    IF v_existe > 0 THEN
        RAISE_APPLICATION_ERROR(-20032, 'USER_REPORTES sigue existiendo tras el rollback.');
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Rollback 25 correcto.');
END;
/
COMMIT;
