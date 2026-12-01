
USE DoñaGumi;
GO

IF OBJECT_ID('dbo.stg_cliente_txt', 'U') IS NULL
    CREATE TABLE dbo.stg_cliente_txt (
        num_linea INT IDENTITY(1,1) NOT NULL,
        linea_raw VARCHAR(MAX) NULL
    );
GO

CREATE OR ALTER VIEW dbo.vw_stg_cliente_txt
AS
    SELECT linea_raw FROM dbo.stg_cliente_txt;
GO

IF OBJECT_ID('dbo.carga_cliente', 'U') IS NULL
    CREATE TABLE dbo.carga_cliente (
        id_carga      INT IDENTITY(1,1) PRIMARY KEY,
        fecha_carga   DATETIME2(0) NOT NULL DEFAULT SYSDATETIME(),
        usuario       SYSNAME      NOT NULL DEFAULT SUSER_SNAME(),
        archivo       VARCHAR(260) NOT NULL,
        solo_validar  BIT          NOT NULL,
        total_lineas  INT NULL,
        aceptados     INT NULL,
        rechazados    INT NULL
    );
GO

IF OBJECT_ID('dbo.carga_cliente_detalle', 'U') IS NULL
    CREATE TABLE dbo.carga_cliente_detalle (
        id_carga      INT           NOT NULL REFERENCES dbo.carga_cliente(id_carga),
        linea_archivo INT           NOT NULL,  
        id_cliente    VARCHAR(50)   NULL,
        resultado     VARCHAR(10)   NOT NULL,  
        motivo        VARCHAR(200)  NOT NULL,   
        linea_texto   VARCHAR(1000) NULL,       
        CONSTRAINT PK_carga_cliente_detalle PRIMARY KEY (id_carga, linea_archivo)
    );
GO

CREATE OR ALTER PROCEDURE dbo.sp_cargar_integrar_cliente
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

        TRUNCATE TABLE dbo.stg_cliente_txt;  

        SET @sql = N'BULK INSERT dbo.vw_stg_cliente_txt
                     FROM ''' + REPLACE(@ARCHIVO, '''', '''''') + N'''
                     WITH (
                         ROWTERMINATOR = ''0x0a'',
                         FIRSTROW      = 2,
                         CODEPAGE      = ''65001''
                     );';
        EXEC (@sql);

        IF NOT EXISTS (SELECT 1 FROM dbo.stg_cliente_txt)
            THROW 50002, 'El archivo no contiene filas de datos.', 1;

      
        ;WITH Lineas AS (
            SELECT num_linea + 1 AS linea_archivo,              
                   REPLACE(linea_raw, CHAR(13), '') AS txt      
            FROM dbo.stg_cliente_txt
        ),
        Posiciones AS (
            SELECT l.linea_archivo, l.txt,
                   a.p1, b.p2, c.p3, d.p4, e.p5, f.p6,
                   CHARINDEX('|', l.txt, f.p6 + 1) AS p7
            FROM Lineas l
            CROSS APPLY (SELECT CHARINDEX('|', l.txt)          AS p1) a
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, a.p1 + 1) AS p2) b
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, b.p2 + 1) AS p3) c
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, c.p3 + 1) AS p4) d
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, d.p4 + 1) AS p5) e
            CROSS APPLY (SELECT CHARINDEX('|', l.txt, e.p5 + 1) AS p6) f
            WHERE LTRIM(RTRIM(ISNULL(l.txt, ''))) <> ''        
        ),
        Formato AS (
            SELECT *,
                   CASE WHEN p1 > 0 AND p2 > p1 AND p3 > p2 AND p4 > p3
                         AND p5 > p4 AND p6 > p5 AND p7 = 0
                        THEN 1 ELSE 0 END AS formato_ok
            FROM Posiciones
        )
        SELECT
            linea_archivo,
            LEFT(txt, 1000) AS linea_texto,
            formato_ok,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, 1,      p1 - 1))),      '') END AS id_cliente,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p1 + 1, p2 - p1 - 1))), '') END AS nombre_cliente,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p2 + 1, p3 - p2 - 1))), '') END AS tipo_cliente,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p3 + 1, p4 - p3 - 1))), '') END AS direccion,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p4 + 1, p5 - p4 - 1))), '') END AS punto_referencia,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p5 + 1, p6 - p5 - 1))), '') END AS id_zona,
            CASE WHEN formato_ok = 1 THEN NULLIF(LTRIM(RTRIM(SUBSTRING(txt, p6 + 1, LEN(txt)))),    '') END AS id_vendedor
        INTO #Parseado
        FROM Formato;

     
        ;WITH Marcado AS (
            SELECT p.*,
                
                   ROW_NUMBER() OVER (PARTITION BY p.id_cliente ORDER BY p.linea_archivo) AS aparicion_txt
            FROM #Parseado p
        )
        SELECT
            m.linea_archivo, m.linea_texto,
            m.id_cliente, m.nombre_cliente, m.tipo_cliente, m.direccion,
            m.punto_referencia, m.id_zona, m.id_vendedor,
            CASE
                WHEN m.formato_ok = 0
                    THEN 'FORMATO: la línea no tiene 7 columnas separadas por |'

                WHEN m.id_cliente IS NULL OR m.nombre_cliente IS NULL
                  OR m.tipo_cliente IS NULL OR m.id_zona IS NULL
                    THEN 'OBLIGATORIO: falta id_cliente, nombre_cliente, tipo_cliente o id_zona'

                WHEN LEN(m.id_cliente) > 10 OR LEN(m.nombre_cliente) > 150
                  OR LEN(m.tipo_cliente) > 30 OR LEN(m.direccion) > 200
                  OR LEN(m.punto_referencia) > 150 OR LEN(m.id_zona) > 10
                  OR LEN(m.id_vendedor) > 10
                    THEN 'LONGITUD: un campo supera el tamaño de su columna'

                WHEN m.tipo_cliente NOT IN ('Bodega', 'Minimarket', 'Panaderia', 'Tottus',
                                            'Plaza Vea', 'Precio Uno', 'Puesto de mercado')
                    THEN 'CHECK: tipo_cliente no está entre los valores permitidos'

                WHEN NOT EXISTS (SELECT 1 FROM dbo.Zonas z WHERE z.id_zona = m.id_zona)
                    THEN 'FK: id_zona no existe en Zonas'

                WHEN m.id_vendedor IS NOT NULL
                 AND NOT EXISTS (SELECT 1 FROM dbo.Vendedores v WHERE v.id_vendedor = m.id_vendedor)
                    THEN 'FK: id_vendedor no existe en Vendedores'

                WHEN m.aparicion_txt > 1
                    THEN 'DUPLICADO_TXT: id_cliente repetido dentro del archivo'

                WHEN c.id_cliente IS NOT NULL
                 AND c.nombre_cliente = m.nombre_cliente
                 AND c.tipo_cliente   = m.tipo_cliente
                 AND ISNULL(c.direccion, '')        = ISNULL(m.direccion, '')
                 AND ISNULL(c.punto_referencia, '') = ISNULL(m.punto_referencia, '')
                 AND c.id_zona                      = m.id_zona
                 AND ISNULL(c.id_vendedor, '')      = ISNULL(m.id_vendedor, '')
                    THEN 'DUPLICADO_BD: el cliente ya existe con los mismos datos'

                WHEN c.id_cliente IS NOT NULL
                    THEN 'DUPLICADO_BD: el id_cliente ya existe con datos distintos'

                ELSE NULL
            END AS motivo_rechazo
        INTO #Validado
        FROM Marcado m
        LEFT JOIN dbo.Clientes c ON c.id_cliente = m.id_cliente;

        BEGIN TRANSACTION;

            INSERT INTO dbo.carga_cliente (archivo, solo_validar)
            VALUES (@ARCHIVO, @SOLO_VALIDAR);
            SET @id_carga = SCOPE_IDENTITY();

            IF @SOLO_VALIDAR = 0
                INSERT INTO dbo.Clientes
                    (id_cliente, nombre_cliente, tipo_cliente, direccion,
                     punto_referencia, id_zona, id_vendedor)
                SELECT
                    CAST(id_cliente       AS VARCHAR(10)),
                    CAST(nombre_cliente   AS VARCHAR(150)),
                    CAST(tipo_cliente     AS VARCHAR(30)),
                    CAST(direccion        AS VARCHAR(200)),
                    CAST(punto_referencia AS VARCHAR(150)),
                    CAST(id_zona          AS VARCHAR(10)),
                    CAST(id_vendedor      AS VARCHAR(10))
                FROM #Validado
                WHERE motivo_rechazo IS NULL;

            INSERT INTO dbo.carga_cliente_detalle
                (id_carga, linea_archivo, id_cliente, resultado, motivo, linea_texto)
            SELECT
                @id_carga,
                linea_archivo,
                LEFT(id_cliente, 50),
                CASE WHEN motivo_rechazo IS NOT NULL THEN 'RECHAZADO'
                     WHEN @SOLO_VALIDAR = 1          THEN 'VALIDO'
                     ELSE 'INSERTADO' END,
                ISNULL(motivo_rechazo, 'OK'),
                linea_texto
            FROM #Validado;

            UPDATE dbo.carga_cliente
            SET total_lineas = (SELECT COUNT(*) FROM #Validado),
                aceptados    = (SELECT COUNT(*) FROM #Validado WHERE motivo_rechazo IS NULL),
                rechazados   = (SELECT COUNT(*) FROM #Validado WHERE motivo_rechazo IS NOT NULL)
            WHERE id_carga = @id_carga;

        COMMIT TRANSACTION;

   
        SELECT id_carga, fecha_carga, archivo,
               CASE WHEN solo_validar = 1 THEN 'SOLO VALIDACIÓN' ELSE 'CARGA' END AS modo,
               total_lineas, aceptados, rechazados,
               CAST(100.0 * aceptados / NULLIF(total_lineas, 0) AS DECIMAL(5,2)) AS pct_aceptados
        FROM dbo.carga_cliente
        WHERE id_carga = @id_carga;

    
        SELECT resultado, motivo,
               COUNT(*) AS filas,
               CAST(100.0 * COUNT(*) / SUM(COUNT(*)) OVER () AS DECIMAL(5,2)) AS porcentaje
        FROM dbo.carga_cliente_detalle
        WHERE id_carga = @id_carga
        GROUP BY resultado, motivo
        ORDER BY filas DESC;

    
        SELECT linea_archivo, id_cliente, motivo, linea_texto
        FROM dbo.carga_cliente_detalle
        WHERE id_carga = @id_carga AND resultado = 'RECHAZADO'
        ORDER BY linea_archivo;

        PRINT 'Carga de clientes finalizada. id_carga = ' + CAST(@id_carga AS VARCHAR(10));

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;   
        THROW;                     
    END CATCH
END;
GO


-- EXEC dbo.sp_cargar_integrar_cliente @ARCHIVO = 'C:\datos\clientes_1000.txt';

