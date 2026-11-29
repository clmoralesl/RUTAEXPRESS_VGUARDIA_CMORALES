-- Script: 23_rollback_envios_cancelacion_issue109.sql
-- Descripcion: rollback de las columnas de cancelacion de USER_ENVIOS.ENVIOS (issue #109).
-- Advertencia: desplegar antes la version anterior de ms-rutaexpress-envios.
-- Respalda los motivos registrados en ENVIOS_CANCELACION_BKP_ISSUE109 antes de borrar columnas.
-- No elimina USER_ENVIOS.ENVIOS_BKP_ISSUE109.
WHENEVER SQLERROR EXIT FAILURE ROLLBACK;
SET SERVEROUTPUT ON;
ALTER SESSION SET CURRENT_SCHEMA = USER_ENVIOS;

DECLARE
    v_col NUMBER := 0; v_filas NUMBER := 0; v_tabla_bkp NUMBER := 0; v_filas_bkp NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v_col FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS';
    IF v_col = 0 THEN
        RAISE_APPLICATION_ERROR(-20011, 'No existe la tabla USER_ENVIOS.ENVIOS. Rollback abortado.');
    END IF;
    SELECT COUNT(*) INTO v_col FROM ALL_TAB_COLS
     WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND column_name = 'MOTIVO_CANCELACION';
    IF v_col > 0 THEN
        EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM USER_ENVIOS.ENVIOS WHERE motivo_cancelacion IS NOT NULL' INTO v_filas;
        SELECT COUNT(*) INTO v_tabla_bkp FROM ALL_TABLES
         WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS_CANCELACION_BKP_ISSUE109';
        IF v_filas > 0 THEN
            IF v_tabla_bkp = 0 THEN
                EXECUTE IMMEDIATE 'CREATE TABLE USER_ENVIOS.ENVIOS_CANCELACION_BKP_ISSUE109 AS
                    SELECT id, motivo_cancelacion, detalle_cancelacion, cancelado_por_email, fecha_cancelacion
                      FROM USER_ENVIOS.ENVIOS WHERE motivo_cancelacion IS NOT NULL';
                DBMS_OUTPUT.PUT_LINE('[INFO] Respaldo ENVIOS_CANCELACION_BKP_ISSUE109 con ' || v_filas || ' filas.');
            ELSE
                EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM USER_ENVIOS.ENVIOS_CANCELACION_BKP_ISSUE109' INTO v_filas_bkp;
                IF v_filas_bkp != v_filas THEN
                    RAISE_APPLICATION_ERROR(-20012, 'ENVIOS_CANCELACION_BKP_ISSUE109 ya existe con ' || v_filas_bkp
                        || ' filas y hay ' || v_filas || ' con motivo. Rollback abortado por seguridad.');
                END IF;
            END IF;
        END IF;
        FOR r IN (SELECT constraint_name FROM ALL_CONSTRAINTS
                   WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS'
                     AND constraint_name IN ('CK_ENVIOS_MOTIVO_CANCELACION', 'CK_ENVIOS_CANCELACION_COHERENTE')) LOOP
            EXECUTE IMMEDIATE 'ALTER TABLE USER_ENVIOS.ENVIOS DROP CONSTRAINT ' || r.constraint_name;
        END LOOP;
        EXECUTE IMMEDIATE 'ALTER TABLE USER_ENVIOS.ENVIOS DROP (motivo_cancelacion, detalle_cancelacion, cancelado_por_email, fecha_cancelacion)';
    END IF;
END;
/

DECLARE v_restantes NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v_restantes FROM ALL_TAB_COLS
     WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS'
       AND column_name IN ('MOTIVO_CANCELACION', 'DETALLE_CANCELACION', 'CANCELADO_POR_EMAIL', 'FECHA_CANCELACION');
    IF v_restantes > 0 THEN
        RAISE_APPLICATION_ERROR(-20013, 'Quedan ' || v_restantes || ' columnas de cancelacion tras el rollback.');
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Rollback 23 correcto.');
END;
/
COMMIT;
