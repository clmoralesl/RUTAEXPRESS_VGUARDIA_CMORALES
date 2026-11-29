-- Script: 22_envios_cancelacion_issue109.sql
-- Descripcion: columnas de cancelacion en USER_ENVIOS.ENVIOS (issue #109).
-- Ejecutar como ADMIN o USER_ENVIOS ANTES de desplegar ms-rutaexpress-envios (ddl-auto=validate).
-- Los envios cancelados antes del issue quedan con las cuatro columnas en NULL.
-- ENVIOS_BKP_ISSUE109 se elimina a mano tras aceptar el issue.
WHENEVER SQLERROR EXIT FAILURE ROLLBACK;
SET SERVEROUTPUT ON;
ALTER SESSION SET CURRENT_SCHEMA = USER_ENVIOS;

DECLARE v_existe NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v_existe FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS';
    IF v_existe = 0 THEN
        RAISE_APPLICATION_ERROR(-20001, 'No existe USER_ENVIOS.ENVIOS.');
    END IF;
    SELECT COUNT(*) INTO v_existe FROM ALL_TAB_COLS WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND column_name = 'DESTINATARIO_EMAIL';
    IF v_existe = 0 THEN
        RAISE_APPLICATION_ERROR(-20002, 'Falta DESTINATARIO_EMAIL: aplicar antes la migracion 18 (issue #92).');
    END IF;
    SELECT COUNT(*) INTO v_existe FROM ALL_TAB_COLS WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND column_name = 'MOTIVO_CANCELACION';
    IF v_existe > 0 THEN
        RAISE_APPLICATION_ERROR(-20003, 'MOTIVO_CANCELACION ya existe: la migracion 22 parece aplicada.');
    END IF;
    SELECT COUNT(*) INTO v_existe FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS_BKP_ISSUE109';
    IF v_existe > 0 THEN
        RAISE_APPLICATION_ERROR(-20004, 'Ya existe USER_ENVIOS.ENVIOS_BKP_ISSUE109. Revisar antes de reejecutar.');
    END IF;
END;
/

CREATE TABLE USER_ENVIOS.ENVIOS_BKP_ISSUE109 AS SELECT * FROM USER_ENVIOS.ENVIOS;

DECLARE v_orig NUMBER; v_bkp NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_orig FROM USER_ENVIOS.ENVIOS;
    SELECT COUNT(*) INTO v_bkp FROM USER_ENVIOS.ENVIOS_BKP_ISSUE109;
    IF v_orig != v_bkp THEN
        RAISE_APPLICATION_ERROR(-20005, 'Respaldo inconsistente: ENVIOS=' || v_orig || ' BKP=' || v_bkp);
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Respaldo ENVIOS_BKP_ISSUE109 con ' || v_bkp || ' filas.');
END;
/

ALTER TABLE USER_ENVIOS.ENVIOS ADD (
    motivo_cancelacion   VARCHAR2(40 CHAR),
    detalle_cancelacion  VARCHAR2(300 CHAR),
    cancelado_por_email  VARCHAR2(254 CHAR),
    fecha_cancelacion    TIMESTAMP
);

ALTER TABLE USER_ENVIOS.ENVIOS ADD CONSTRAINT ck_envios_motivo_cancelacion CHECK (
    motivo_cancelacion IS NULL OR motivo_cancelacion IN (
        'CLIENTE_DESISTE', 'DATOS_INCORRECTOS', 'PAQUETE_NO_ADMITIDO',
        'NO_PRESENTADO_EN_SUCURSAL', 'DIRECCION_INVALIDA', 'OTRO'));

ALTER TABLE USER_ENVIOS.ENVIOS ADD CONSTRAINT ck_envios_cancelacion_coherente CHECK (
    (motivo_cancelacion IS NULL AND detalle_cancelacion IS NULL
        AND cancelado_por_email IS NULL AND fecha_cancelacion IS NULL)
 OR (motivo_cancelacion IS NOT NULL AND fecha_cancelacion IS NOT NULL AND estado = 'CANCELADO'
        AND (motivo_cancelacion <> 'OTRO' OR detalle_cancelacion IS NOT NULL)));

COMMENT ON COLUMN USER_ENVIOS.ENVIOS.motivo_cancelacion IS 'Codigo del motivo de cancelacion (issue #109); interno, no se publica en el rastreo';
COMMENT ON COLUMN USER_ENVIOS.ENVIOS.detalle_cancelacion IS 'Detalle normalizado (NFC, espacios colapsados); obligatorio con OTRO';
COMMENT ON COLUMN USER_ENVIOS.ENVIOS.cancelado_por_email IS 'Correo normalizado de quien cancelo';

DECLARE v_col NUMBER; v_ck NUMBER; v_filas NUMBER; v_bkp NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_col FROM ALL_TAB_COLS
     WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND nullable = 'Y'
       AND ((column_name = 'MOTIVO_CANCELACION' AND data_type = 'VARCHAR2' AND char_length = 40 AND char_used = 'C')
         OR (column_name = 'DETALLE_CANCELACION' AND data_type = 'VARCHAR2' AND char_length = 300 AND char_used = 'C')
         OR (column_name = 'CANCELADO_POR_EMAIL' AND data_type = 'VARCHAR2' AND char_length = 254 AND char_used = 'C')
         OR (column_name = 'FECHA_CANCELACION' AND data_type LIKE 'TIMESTAMP%'));
    IF v_col != 4 THEN
        RAISE_APPLICATION_ERROR(-20006, 'Las columnas de cancelacion no quedaron como se esperaba: ' || v_col || ' de 4.');
    END IF;
    SELECT COUNT(*) INTO v_ck FROM ALL_CONSTRAINTS
     WHERE owner = 'USER_ENVIOS' AND table_name = 'ENVIOS' AND constraint_type = 'C'
       AND constraint_name IN ('CK_ENVIOS_MOTIVO_CANCELACION', 'CK_ENVIOS_CANCELACION_COHERENTE')
       AND status = 'ENABLED';
    IF v_ck != 2 THEN
        RAISE_APPLICATION_ERROR(-20007, 'Faltan restricciones de cancelacion: ' || v_ck || ' de 2.');
    END IF;
    SELECT COUNT(*) INTO v_filas FROM USER_ENVIOS.ENVIOS;
    SELECT COUNT(*) INTO v_bkp FROM USER_ENVIOS.ENVIOS_BKP_ISSUE109;
    IF v_filas != v_bkp THEN
        RAISE_APPLICATION_ERROR(-20008, 'Filas distintas tras migrar: ' || v_filas || ' frente a ' || v_bkp);
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Migracion 22 correcta: ' || v_filas || ' filas.');
END;
/
COMMIT;
