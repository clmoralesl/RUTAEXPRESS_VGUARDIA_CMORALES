-- Script: 20_tickets_picking_issue93.sql
-- Descripcion: tablas ZONA_PICKING_REGION (semilla de 16 regiones) y TICKETS_PICKING (issue #93).
-- Ejecutar como ADMIN o USER_ENVIOS, ANTES de desplegar ms-rutaexpress-envios (ddl-auto=validate).
-- DDL aditivo: no modifica ENVIOS, por eso no hay respaldo previo; el respaldo de tickets lo hace el rollback 21.
-- Los envios aceptados antes de este script no reciben ticket.
WHENEVER SQLERROR EXIT FAILURE ROLLBACK;
SET SERVEROUTPUT ON;
ALTER SESSION SET CURRENT_SCHEMA = USER_ENVIOS;

DECLARE v NUMBER := 0;
BEGIN
    SELECT COUNT(*) INTO v FROM ALL_TABLES WHERE owner = 'USER_ENVIOS' AND table_name IN ('ENVIOS', 'REGIONES');
    IF v != 2 THEN
        RAISE_APPLICATION_ERROR(-20101, 'Faltan USER_ENVIOS.ENVIOS o USER_ENVIOS.REGIONES.');
    END IF;
    SELECT COUNT(*) INTO v FROM USER_ENVIOS.REGIONES WHERE id_region BETWEEN 1 AND 16;
    IF v != 16 THEN
        RAISE_APPLICATION_ERROR(-20102, 'REGIONES no tiene las 16 regiones de 06_catalogo_geografico.sql.');
    END IF;
    SELECT COUNT(*) INTO v FROM ALL_TABLES WHERE owner = 'USER_ENVIOS'
       AND table_name IN ('ZONA_PICKING_REGION', 'TICKETS_PICKING', 'TICKETS_PICKING_BKP_ISSUE93');
    IF v > 0 THEN
        RAISE_APPLICATION_ERROR(-20103, 'La migracion 20 parece aplicada o queda un respaldo del rollback: revisar antes de reejecutar.');
    END IF;
END;
/

CREATE TABLE USER_ENVIOS.ZONA_PICKING_REGION (
    id_region     NUMBER(2)          NOT NULL,
    zona_picking  VARCHAR2(20 CHAR)  NOT NULL,
    CONSTRAINT pk_zona_picking_region PRIMARY KEY (id_region),
    CONSTRAINT fk_zona_picking_region FOREIGN KEY (id_region) REFERENCES USER_ENVIOS.REGIONES (id_region),
    CONSTRAINT ck_zona_picking_region CHECK (zona_picking IN ('ZONA-NORTE', 'ZONA-CENTRO', 'ZONA-METRO', 'ZONA-SUR', 'ZONA-AUSTRAL'))
);

CREATE TABLE USER_ENVIOS.TICKETS_PICKING (
    id                   NUMBER GENERATED ALWAYS AS IDENTITY (START WITH 1 INCREMENT BY 1),
    envio_id             NUMBER             NOT NULL,
    zona_picking         VARCHAR2(20 CHAR)  NOT NULL,
    estado               VARCHAR2(20 CHAR)  DEFAULT 'PENDIENTE' NOT NULL,
    fecha_creacion       TIMESTAMP(6)       DEFAULT SYSTIMESTAMP NOT NULL,
    fecha_generacion     TIMESTAMP(6),
    fecha_preparacion    TIMESTAMP(6),
    preparado_por_oid    VARCHAR2(36 CHAR),
    preparado_por_email  VARCHAR2(254 CHAR),
    CONSTRAINT pk_tickets_picking PRIMARY KEY (id),
    CONSTRAINT uq_tickets_picking_envio UNIQUE (envio_id),
    CONSTRAINT fk_tickets_picking_envio FOREIGN KEY (envio_id) REFERENCES USER_ENVIOS.ENVIOS (id) ON DELETE CASCADE,
    CONSTRAINT ck_tickets_picking_estado CHECK (estado IN ('PENDIENTE', 'GENERADO', 'PREPARADO')),
    CONSTRAINT ck_tickets_picking_zona CHECK (zona_picking IN ('ZONA-NORTE', 'ZONA-CENTRO', 'ZONA-METRO', 'ZONA-SUR', 'ZONA-AUSTRAL', 'ZONA-GENERAL')),
    CONSTRAINT ck_tickets_picking_ciclo CHECK (
        (estado = 'PENDIENTE' AND fecha_generacion IS NULL AND fecha_preparacion IS NULL AND preparado_por_oid IS NULL)
     OR (estado = 'GENERADO' AND fecha_generacion IS NOT NULL AND fecha_preparacion IS NULL AND preparado_por_oid IS NULL)
     OR (estado = 'PREPARADO' AND fecha_generacion IS NOT NULL AND fecha_preparacion IS NOT NULL AND preparado_por_oid IS NOT NULL))
);

CREATE INDEX USER_ENVIOS.idx_tickets_picking_filtro ON USER_ENVIOS.TICKETS_PICKING (estado, zona_picking, fecha_creacion);

COMMENT ON TABLE USER_ENVIOS.TICKETS_PICKING IS 'Ticket de picking de bodega: uno por envio aceptado (issue #93)';
COMMENT ON COLUMN USER_ENVIOS.TICKETS_PICKING.preparado_por_oid IS 'oid de Entra ID de quien marco el ticket como preparado';
COMMENT ON TABLE USER_ENVIOS.ZONA_PICKING_REGION IS 'Equivalencia region de destino y zona de picking; sin fila se usa ZONA-GENERAL';

INSERT INTO USER_ENVIOS.ZONA_PICKING_REGION (id_region, zona_picking)
SELECT id_region, zona FROM (
    SELECT 15 id_region, 'ZONA-NORTE' zona FROM DUAL UNION ALL SELECT 1, 'ZONA-NORTE' FROM DUAL UNION ALL
    SELECT 2, 'ZONA-NORTE' FROM DUAL UNION ALL SELECT 3, 'ZONA-NORTE' FROM DUAL UNION ALL
    SELECT 4, 'ZONA-NORTE' FROM DUAL UNION ALL SELECT 5, 'ZONA-CENTRO' FROM DUAL UNION ALL
    SELECT 6, 'ZONA-CENTRO' FROM DUAL UNION ALL SELECT 7, 'ZONA-CENTRO' FROM DUAL UNION ALL
    SELECT 13, 'ZONA-METRO' FROM DUAL UNION ALL SELECT 16, 'ZONA-SUR' FROM DUAL UNION ALL
    SELECT 8, 'ZONA-SUR' FROM DUAL UNION ALL SELECT 9, 'ZONA-SUR' FROM DUAL UNION ALL
    SELECT 14, 'ZONA-SUR' FROM DUAL UNION ALL SELECT 10, 'ZONA-SUR' FROM DUAL UNION ALL
    SELECT 11, 'ZONA-AUSTRAL' FROM DUAL UNION ALL SELECT 12, 'ZONA-AUSTRAL' FROM DUAL);

DECLARE v_zonas NUMBER; v_tickets NUMBER; v_ck NUMBER;
BEGIN
    SELECT COUNT(*) INTO v_zonas FROM USER_ENVIOS.ZONA_PICKING_REGION;
    IF v_zonas != 16 THEN
        RAISE_APPLICATION_ERROR(-20104, 'Semilla de zonas incompleta: ' || v_zonas || ' filas.');
    END IF;
    SELECT COUNT(*) INTO v_tickets FROM USER_ENVIOS.TICKETS_PICKING;
    SELECT COUNT(*) INTO v_ck FROM ALL_CONSTRAINTS WHERE owner = 'USER_ENVIOS' AND table_name = 'TICKETS_PICKING'
       AND constraint_name IN ('UQ_TICKETS_PICKING_ENVIO', 'FK_TICKETS_PICKING_ENVIO', 'CK_TICKETS_PICKING_ESTADO',
                               'CK_TICKETS_PICKING_ZONA', 'CK_TICKETS_PICKING_CICLO');
    IF v_ck != 5 THEN
        RAISE_APPLICATION_ERROR(-20105, 'Faltan restricciones en TICKETS_PICKING: ' || v_ck || ' de 5.');
    END IF;
    DBMS_OUTPUT.PUT_LINE('[INFO] Migracion 20 correcta: ' || v_zonas || ' zonas, ' || v_tickets || ' tickets.');
END;
/
COMMIT;
