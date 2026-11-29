-- Script: 18_envios_destinatario_email_issue92.sql
-- Descripcion: columna opcional DESTINATARIO_EMAIL en USER_ENVIOS.ENVIOS (issue #92).
-- Ejecutar como ADMIN o USER_ENVIOS, ANTES de desplegar ms-rutaexpress-envios (ddl-auto=validate).
-- Las filas existentes quedan con DESTINATARIO_EMAIL en NULL y no reciben correo al destinatario.
-- ENVIOS_BKP_ISSUE92 se elimina a mano tras aceptar el issue.
WHENEVER SQLERROR EXIT FAILURE ROLLBACK;
SET SERVEROUTPUT ON;
ALTER SESSION SET CURRENT_SCHEMA = USER_ENVIOS;

DECLARE v_existe NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v_existe FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS';
    IF v_existe = 0 THEN
        RAISE_APPLICATION_ERROR(-20001, 'No existe USER_ENVIOS.ENVIOS.');
    END IF;
    SELECT COUNT(*) INTO v_existe FROM ALL_TAB_COLS WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND column_name = 'REMITENTE_EMAIL';
    IF v_existe = 0 THEN
        RAISE_APPLICATION_ERROR(-20002, 'Falta REMITENTE_EMAIL: aplicar antes la migracion 12 (issue #88).');
    END IF;
    SELECT COUNT(*) INTO v_existe FROM ALL_TAB_COLS WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND column_name = 'DESTINATARIO_EMAIL';
    IF v_existe > 0 THEN
        RAISE_APPLICATION_ERROR(-20003, 'La columna DESTINATARIO_EMAIL ya existe: la migracion 18 parece aplicada.');
    END IF;
    SELECT COUNT(*) INTO v_existe FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS_BKP_ISSUE92';
    IF v_existe > 0 THEN
        RAISE_APPLICATION_ERROR(-20004, 'Ya existe USER_ENVIOS.ENVIOS_BKP_ISSUE92. Revisar antes de reejecutar.');
    END IF;
END;
/

CREATE TABLE USER_ENVIOS.ENVIOS_BKP_ISSUE92 AS SELECT * FROM USER_ENVIOS.ENVIOS;

DECLARE v_orig NUMBER; v_bkp NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_orig FROM USER_ENVIOS.ENVIOS;
    SELECT COUNT(*) INTO v_bkp FROM USER_ENVIOS.ENVIOS_BKP_ISSUE92;
    IF v_orig != v_bkp THEN
        RAISE_APPLICATION_ERROR(-20005, 'Respaldo inconsistente: ENVIOS=' || v_orig || ' BKP=' || v_bkp);
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Respaldo ENVIOS_BKP_ISSUE92 con ' || v_bkp || ' filas.');
END;
/

ALTER TABLE USER_ENVIOS.ENVIOS ADD (destinatario_email VARCHAR2(254 CHAR));

COMMENT ON COLUMN USER_ENVIOS.ENVIOS.destinatario_email IS 'Correo del destinatario normalizado (strip, NFC, minusculas); solo para notificaciones, no otorga visibilidad';

DECLARE v_col NUMBER; v_filas NUMBER; v_bkp NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_col FROM ALL_TAB_COLS
     WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND column_name = 'DESTINATARIO_EMAIL'
       AND data_type = 'VARCHAR2' AND char_length = 254 AND char_used = 'C' AND nullable = 'Y';
    IF v_col != 1 THEN
        RAISE_APPLICATION_ERROR(-20006, 'DESTINATARIO_EMAIL no quedo como VARCHAR2(254 CHAR) opcional.');
    END IF;
    SELECT COUNT(*) INTO v_filas FROM USER_ENVIOS.ENVIOS;
    SELECT COUNT(*) INTO v_bkp FROM USER_ENVIOS.ENVIOS_BKP_ISSUE92;
    IF v_filas != v_bkp THEN
        RAISE_APPLICATION_ERROR(-20007, 'Filas distintas tras migrar: ' || v_filas || ' frente a ' || v_bkp);
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Migracion 18 correcta: ' || v_filas || ' filas.');
END;
/
COMMIT;
