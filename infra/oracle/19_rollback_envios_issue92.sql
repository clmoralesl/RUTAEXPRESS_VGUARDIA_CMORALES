-- Script: 19_rollback_envios_issue92.sql
-- Descripcion: rollback de la columna DESTINATARIO_EMAIL en USER_ENVIOS.ENVIOS (issue #92).
-- Advertencia: desplegar antes la version anterior de ms-rutaexpress-envios.
-- No elimina USER_ENVIOS.ENVIOS ni USER_ENVIOS.ENVIOS_BKP_ISSUE92.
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
     WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND column_name = 'DESTINATARIO_EMAIL';
    IF v_col > 0 THEN
        EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM USER_ENVIOS.ENVIOS WHERE destinatario_email IS NOT NULL' INTO v_filas;
        SELECT COUNT(*) INTO v_tabla_bkp FROM ALL_TABLES
         WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS_DESTINATARIO_BKP_ISSUE92';
        IF v_filas > 0 THEN
            IF v_tabla_bkp = 0 THEN
                EXECUTE IMMEDIATE 'CREATE TABLE USER_ENVIOS.ENVIOS_DESTINATARIO_BKP_ISSUE92 AS
                    SELECT id, destinatario_email FROM USER_ENVIOS.ENVIOS WHERE destinatario_email IS NOT NULL';
                DBMS_OUTPUT.PUT_LINE('[INFO] Respaldo ENVIOS_DESTINATARIO_BKP_ISSUE92 con ' || v_filas || ' filas.');
            ELSE
                EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM USER_ENVIOS.ENVIOS_DESTINATARIO_BKP_ISSUE92' INTO v_filas_bkp;
                IF v_filas_bkp != v_filas THEN
                    RAISE_APPLICATION_ERROR(-20012, 'ENVIOS_DESTINATARIO_BKP_ISSUE92 ya existe con ' || v_filas_bkp
                        || ' filas y hay ' || v_filas || ' con correo. Rollback abortado por seguridad.');
                END IF;
            END IF;
        END IF;
        EXECUTE IMMEDIATE 'ALTER TABLE USER_ENVIOS.ENVIOS DROP COLUMN destinatario_email';
    END IF;
END;
/

DECLARE v_restantes NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v_restantes FROM ALL_TAB_COLS
     WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND column_name = 'DESTINATARIO_EMAIL';
    IF v_restantes > 0 THEN
        RAISE_APPLICATION_ERROR(-20013, 'DESTINATARIO_EMAIL persiste tras el rollback.');
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Rollback 19 correcto.');
END;
/
COMMIT;
