
USE DoñaGumi;
GO

IF OBJECT_ID('dbo.stg_venta_txt', 'U') IS NULL
    CREATE TABLE dbo.stg_venta_txt (
        num_linea INT IDENTITY(1,1) NOT NULL,   
        linea_raw VARCHAR(MAX) NULL
    );
GO

CREATE OR ALTER VIEW dbo.vw_stg_venta_txt
AS
    SELECT linea_raw FROM dbo.stg_venta_txt;  
GO

IF OBJECT_ID('dbo.carga_venta', 'U') IS NULL
    CREATE TABLE dbo.carga_venta (
        id_carga      INT IDENTITY(1,1) PRIMARY KEY,
        fecha_carga   DATETIME2(0) NOT NULL DEFAULT SYSDATETIME(),
        usuario       SYSNAME      NOT NULL DEFAULT SUSER_SNAME(),
        archivo       VARCHAR(260) NOT NULL,
        solo_validar  BIT          NOT NULL,
        total_lineas  INT NULL,
        aceptados     INT NULL,
        rechazados    INT NULL,
        monto_aceptado DECIMAL(14,2) NULL     
    );
GO

IF OBJECT_ID('dbo.carga_venta_detalle', 'U') IS NULL
    CREATE TABLE dbo.carga_venta_detalle (
        id_carga      INT           NOT NULL REFERENCES dbo.carga_venta(id_carga),
        linea_archivo INT           NOT NULL,   
        id_venta      VARCHAR(50)   NULL,
        resultado     VARCHAR(10)   NOT NULL, 
        motivo        VARCHAR(200)  NOT NULL,
        linea_texto   VARCHAR(1000) NULL,
        CONSTRAINT PK_carga_venta_detalle PRIMARY KEY (id_carga, linea_archivo)
    );
GO

CREATE OR ALTER PROCEDURE dbo.sp_cargar_integrar_venta
    @ARCHIVO      VARCHAR(260) = '',
    @SOLO_VALIDAR BIT = 0         
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @sql      NVARCHAR(MAX);
    DECLARE @id_carga INT;

    IF LTRIM(RTRIM(ISNULL(@ARCHIVO, ''))) = ''
        THROW 50001, 'Debe proporcionar la ruta del archivo TXT.', 1;

    BEGIN TRY

    
        TRUNCATE TABLE dbo.stg_venta_txt;

        SET @sql = N'BULK INSERT dbo.vw_stg_venta_txt
                     FROM ''' + REPLACE(@ARCHIVO, '''', '''''') + N'''
                     WITH (
                         ROWTERMINATOR = ''0x0a'',
                         FIRSTROW      = 2,
                         CODEPAGE      = ''65001''
                     );';
        EXEC (@sql);

        IF NOT EXISTS (SELECT 1 FROM dbo.stg_venta_txt)
            THROW 50002, 'El archivo no contiene filas de datos.', 1;

        ;WITH Lineas AS (
            SELECT num_linea + 1 AS linea_archivo,
                   REPLACE(linea_raw, CHAR(13), '') AS txt
            FROM dbo.stg_venta_txt
        ),
        Posiciones AS (
            SELECT l.linea_archivo, l.txt,
                   a.p1, b.p2, c.p3, d.p4, e.p5, f.p6, g.p7, h.p8, i.p9,
                   CHARINDEX('|', l.txt, i.p9 + 1) AS p10
            FROM Lineas l
            CROSS APPLY (SELECT CHARINDEX('|', l.txt)          AS p1) a
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, a.p1 + 1) AS p2) b
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, b.p2 + 1) AS p3) c
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, c.p3 + 1) AS p4) d
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, d.p4 + 1) AS p5) e
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, e.p5 + 1) AS p6) f
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, f.p6 + 1) AS p7) g
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, g.p7 + 1) AS p8) h
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, h.p8 + 1) AS p9) i
            WHERE LTRIM(RTRIM(ISNULL(l.txt, ''))) <> ''
        ),
        Formato AS (
            SELECT *,
                   CASE WHEN p1 > 0  AND p2 > p1 AND p3 > p2 AND p4 > p3 AND p5 > p4
                         AND p6 > p5 AND p7 > p6 AND p8 > p7 AND p9 > p8 AND p10 = 0
                        THEN 1 ELSE 0 END AS formato_ok
            FROM Posiciones
        )
        SELECT
            linea_archivo,
            LEFT(txt, 1000) AS linea_texto,
            formato_ok,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, 1,      p1 - 1))),      '') END AS id_venta,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p1 + 1, p2 - p1 - 1))), '') END AS fecha_txt,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p2 + 1, p3 - p2 - 1))), '') END AS id_cliente,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p3 + 1, p4 - p3 - 1))), '') END AS id_vendedor,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p4 + 1, p5 - p4 - 1))), '') END AS id_unidad,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p5 + 1, p6 - p5 - 1))), '') END AS id_zona,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p6 + 1, p7 - p6 - 1))), '') END AS id_recorrido,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p7 + 1, p8 - p7 - 1))), '') END AS documento,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p8 + 1, p9 - p8 - 1))), '') END AS tipo_precio,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p9 + 1, LEN(txt)))),    '') END AS total_txt
        INTO #Parseado
        FROM Formato;

   
        ;WITH Marcado AS (
            SELECT p.*,
                   TRY_CONVERT(DATE, p.fecha_txt, 23)         AS fecha,   -- estilo 23 = AAAA-MM-DD
                   TRY_CONVERT(DECIMAL(10,2), p.total_txt)    AS total,
                   ROW_NUMBER() OVER (PARTITION BY p.id_venta  ORDER BY p.linea_archivo) AS aparicion_id,
                   ROW_NUMBER() OVER (PARTITION BY p.documento ORDER BY p.linea_archivo) AS aparicion_doc
            FROM #Parseado p
        )
        SELECT
            m.linea_archivo, m.linea_texto,
            m.id_venta, m.fecha, m.id_cliente, m.id_vendedor, m.id_unidad, m.id_zona,
            m.id_recorrido, m.documento, m.tipo_precio, m.total,
            CASE
                WHEN m.formato_ok = 0
                    THEN 'FORMATO: la línea no tiene 10 columnas separadas por |'

                WHEN m.id_venta IS NULL OR m.fecha_txt IS NULL OR m.id_cliente IS NULL
                  OR m.id_vendedor IS NULL OR m.id_unidad IS NULL OR m.id_zona IS NULL
                  OR m.id_recorrido IS NULL OR m.documento IS NULL OR m.tipo_precio IS NULL
                  OR m.total_txt IS NULL
                    THEN 'OBLIGATORIO: hay una columna vacía'

                WHEN LEN(m.id_venta) > 10 OR LEN(m.id_cliente) > 10 OR LEN(m.id_vendedor) > 10
                  OR LEN(m.id_unidad) > 10 OR LEN(m.id_zona) > 10 OR LEN(m.id_recorrido) > 10
                  OR LEN(m.documento) > 20 OR LEN(m.tipo_precio) > 10
                    THEN 'LONGITUD: un campo supera el tamaño de su columna'

                WHEN m.fecha IS NULL
                    THEN 'TIPO DE DATO: fecha inválida (formato esperado AAAA-MM-DD)'
                WHEN m.total IS NULL
                    THEN 'TIPO DE DATO: total no es un número válido'

                WHEN m.tipo_precio NOT IN ('Unitario', 'Mayor')
                    THEN 'CHECK: tipo_precio debe ser Unitario o Mayor'
                WHEN m.total < 0
                    THEN 'CHECK: total no puede ser negativo'

                WHEN NOT EXISTS (SELECT 1 FROM dbo.Clientes   x WHERE x.id_cliente   = m.id_cliente)
                    THEN 'FK: id_cliente no existe en Clientes'
                WHEN NOT EXISTS (SELECT 1 FROM dbo.Vendedores x WHERE x.id_vendedor  = m.id_vendedor)
                    THEN 'FK: id_vendedor no existe en Vendedores'
                WHEN NOT EXISTS (SELECT 1 FROM dbo.Unidades   x WHERE x.id_unidad    = m.id_unidad)
                    THEN 'FK: id_unidad no existe en Unidades'
                WHEN NOT EXISTS (SELECT 1 FROM dbo.Zonas      x WHERE x.id_zona      = m.id_zona)
                    THEN 'FK: id_zona no existe en Zonas'
                WHEN r.id_recorrido IS NULL
                    THEN 'FK: id_recorrido no existe en Recorridos'

                WHEN r.id_vendedor <> m.id_vendedor OR r.id_unidad <> m.id_unidad OR r.id_zona <> m.id_zona
                    THEN 'COHERENCIA: vendedor, unidad o zona no coinciden con el recorrido'

                WHEN m.aparicion_id > 1
                    THEN 'DUPLICADO_TXT: id_venta repetido dentro del archivo'

                WHEN v.id_venta IS NOT NULL
                 AND v.fecha = m.fecha AND v.id_cliente = m.id_cliente
                 AND v.id_vendedor = m.id_vendedor AND v.id_unidad = m.id_unidad
                 AND v.id_zona = m.id_zona AND v.id_recorrido = m.id_recorrido
                 AND v.documento = m.documento AND v.tipo_precio = m.tipo_precio
                 AND v.total = m.total
                    THEN 'DUPLICADO_BD: la venta ya existe con los mismos datos'
                WHEN v.id_venta IS NOT NULL
                    THEN 'DUPLICADO_BD: el id_venta ya existe con datos distintos'

                WHEN m.aparicion_doc > 1
                  OR EXISTS (SELECT 1 FROM dbo.Ventas x WHERE x.documento = m.documento)
                    THEN 'DOCUMENTO: el número de boleta/factura ya está usado por otra venta'

                ELSE NULL
            END AS motivo_rechazo
        INTO #Validado
        FROM Marcado m
        LEFT JOIN dbo.Recorridos r ON r.id_recorrido = m.id_recorrido
        LEFT JOIN dbo.Ventas     v ON v.id_venta     = m.id_venta;

        BEGIN TRANSACTION;

            INSERT INTO dbo.carga_venta (archivo, solo_validar) VALUES (@ARCHIVO, @SOLO_VALIDAR);
            SET @id_carga = SCOPE_IDENTITY();

            IF @SOLO_VALIDAR = 0
                INSERT INTO dbo.Ventas
                    (id_venta, fecha, id_cliente, id_vendedor, id_unidad, id_zona,
                     id_recorrido, documento, tipo_precio, total)
                SELECT
                    CAST(id_venta     AS VARCHAR(10)), fecha,
                    CAST(id_cliente   AS VARCHAR(10)), CAST(id_vendedor  AS VARCHAR(10)),
                    CAST(id_unidad    AS VARCHAR(10)), CAST(id_zona      AS VARCHAR(10)),
                    CAST(id_recorrido AS VARCHAR(10)), CAST(documento    AS VARCHAR(20)),
                    CAST(tipo_precio  AS VARCHAR(10)), total
                FROM #Validado
                WHERE motivo_rechazo IS NULL;

            INSERT INTO dbo.carga_venta_detalle
                (id_carga, linea_archivo, id_venta, resultado, motivo, linea_texto)
            SELECT
                @id_carga, linea_archivo, LEFT(id_venta, 50),
                CASE WHEN motivo_rechazo IS NOT NULL THEN 'RECHAZADO'
                     WHEN @SOLO_VALIDAR = 1          THEN 'VALIDO'
                     ELSE 'INSERTADO' END,
                ISNULL(motivo_rechazo, 'OK'),
                linea_texto
            FROM #Validado;

            UPDATE dbo.carga_venta
            SET total_lineas   = (SELECT COUNT(*) FROM #Validado),
                aceptados      = (SELECT COUNT(*) FROM #Validado WHERE motivo_rechazo IS NULL),
                rechazados     = (SELECT COUNT(*) FROM #Validado WHERE motivo_rechazo IS NOT NULL),
                monto_aceptado = (SELECT ISNULL(SUM(total), 0) FROM #Validado WHERE motivo_rechazo IS NULL)
            WHERE id_carga = @id_carga;

        COMMIT TRANSACTION;

        SELECT id_carga, fecha_carga, archivo,
               CASE WHEN solo_validar = 1 THEN 'SOLO VALIDACIÓN' ELSE 'CARGA' END AS modo,
               total_lineas, aceptados, rechazados,
               CAST(100.0 * aceptados / NULLIF(total_lineas, 0) AS DECIMAL(5,2)) AS pct_aceptados,
               monto_aceptado
        FROM dbo.carga_venta
        WHERE id_carga = @id_carga;

        SELECT resultado, motivo,
               COUNT(*) AS filas,
               CAST(100.0 * COUNT(*) / SUM(COUNT(*)) OVER () AS DECIMAL(5,2)) AS porcentaje
        FROM dbo.carga_venta_detalle
        WHERE id_carga = @id_carga
        GROUP BY resultado, motivo
        ORDER BY filas DESC;

        SELECT linea_archivo, id_venta, motivo, linea_texto
        FROM dbo.carga_venta_detalle
        WHERE id_carga = @id_carga AND resultado = 'RECHAZADO'
        ORDER BY linea_archivo;

        PRINT 'Carga de ventas finalizada. id_carga = ' + CAST(@id_carga AS VARCHAR(10));

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

-- EXEC dbo.sp_cargar_integrar_venta @ARCHIVO = 'C:\datos\ventas_3000.txt';

