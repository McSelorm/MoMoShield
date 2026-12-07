/*****************************************************************************************************************
NAME:    03_create_helpers.sql
PURPOSE: Helper objects used to build the test data.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 5 seconds

NOTES:
    util.Numbers  - a table holding the numbers 1 to 100,000. Joining to it lets us make thousands of rows
                    at once without a slow WHILE loop (this is called "set-based" thinking).
    util.fn_Rand  - a "repeatable random" number. Normal RAND() gives different numbers every run.
                    fn_Rand turns a text seed into a number using a hash, so the SAME seed always gives
                    the SAME number. That means everyone who runs this project gets exactly the same data,
                    and the results in the README can be checked by anyone.
******************************************************************************************************************/

USE MoMoShield;
GO

CREATE TABLE util.Numbers
(
    N INT NOT NULL CONSTRAINT PK_Numbers PRIMARY KEY
);

INSERT INTO util.Numbers (N)
SELECT TOP (100000)
       ROW_NUMBER() OVER (ORDER BY (SELECT NULL))
FROM sys.all_objects AS a
CROSS JOIN sys.all_objects AS b;
GO

CREATE OR ALTER FUNCTION util.fn_Rand
(
    @Seed          VARCHAR(100),
    @MaxExclusive  INT
)
RETURNS INT
WITH SCHEMABINDING
AS
BEGIN
    /* Take the last 8 bytes of an MD5 hash as a big number, then fold it into the range 0 .. @MaxExclusive - 1 */
    DECLARE @Hash BIGINT = CAST(HASHBYTES('MD5', @Seed) AS BIGINT);

    RETURN CAST(((@Hash % @MaxExclusive) + @MaxExclusive) % @MaxExclusive AS INT);
END;
GO

PRINT 'Helper objects created. Quick check - these two numbers must be the same:';
SELECT util.fn_Rand('hello', 1000) AS FirstTry,
       util.fn_Rand('hello', 1000) AS SecondTry;
GO
