-- Script: 21_rollback_tickets_picking_issue93.sql
-- Descripcion: revierte la migracion 20 (issue #93). Respalda los tickets en TICKETS_PICKING_BKP_ISSUE93.
-- Ejecutar DESPUES de volver ms-rutaexpress-envios a la version anterior. El respaldo se elimina a mano.
WHENEVER SQLERROR EXIT FAILURE ROLLBACK;
SET SERVEROUTPUT ON;
ALTER SESSION SET CURRENT_SCHEMA = USER_ENVIOS;

DECLARE v NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name IN ('ZONA_PICKING_REGION', 'TICKETS_PICKING');
    IF v != 2 THEN
        RAISE_APPLICATION_ERROR(-20111, 'La migracion 20 no esta aplicada completa: ' || v || ' de 2 tablas.');
    END IF;
    SELECT COUNT(*) INTO v FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name = 'TICKETS_PICKING_BKP_ISSUE93';
    IF v > 0 THEN
        RAISE_APPLICATION_ERROR(-20112, 'Ya existe TICKETS_PICKING_BKP_ISSUE93. Revisar antes de reejecutar.');
    END IF;
END;
/

CREATE TABLE USER_ENVIOS.TICKETS_PICKING_BKP_ISSUE93 AS SELECT * FROM USER_ENVIOS.TICKETS_PICKING;

DECLARE v_orig NUMBER; v_bkp NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_orig FROM USER_ENVIOS.TICKETS_PICKING;
    SELECT COUNT(*) INTO v_bkp FROM USER_ENVIOS.TICKETS_PICKING_BKP_ISSUE93;
    IF v_orig != v_bkp THEN
        RAISE_APPLICATION_ERROR(-20113, 'Respaldo inconsistente: TICKETS=' || v_orig || ' BKP=' || v_bkp);
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Respaldo TICKETS_PICKING_BKP_ISSUE93 con ' || v_bkp || ' filas.');
END;
/

DROP TABLE USER_ENVIOS.TICKETS_PICKING PURGE;
DROP TABLE USER_ENVIOS.ZONA_PICKING_REGION PURGE;

DECLARE v NUMBER;
BEGIN
    SELECT COUNT(*) INTO v FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name IN ('ZONA_PICKING_REGION', 'TICKETS_PICKING');
    IF v != 0 THEN
        RAISE_APPLICATION_ERROR(-20114, 'El rollback no elimino las tablas: quedan ' || v);
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Rollback 21 correcto.');
END;
/
COMMIT;
