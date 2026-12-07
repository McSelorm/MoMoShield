/*****************************************************************************************************************
NAME:    05_generate_customers_wallets.sql
PURPOSE: Create 600 fake customers (each with one wallet and one phone) and 40 mobile money agents.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 10 seconds

NOTES:
    - No WHILE loops. Every table is filled with ONE set-based INSERT that joins to util.Numbers.
    - Regions are weighted like real life: about 30% Greater Accra, 20% Ashanti, the rest spread out.
    - KYC level (how well the customer is verified) sets the wallet's daily sending limit:
          KYC 1 = GHS 2,000    KYC 2 = GHS 10,000    KYC 3 = GHS 25,000
    - Balances start at 0 here. Script 06 sets them after all transactions exist.
******************************************************************************************************************/

USE MoMoShield;
GO

SET NOCOUNT ON;

DECLARE @CustomerCount INT = 600;
DECLARE @AgentCount    INT = 40;

/* ---------- Name lists ---------- */
DECLARE @First TABLE (Idx INT IDENTITY(0,1) PRIMARY KEY, FirstName VARCHAR(30) NOT NULL, Gender CHAR(1) NOT NULL);
INSERT INTO @First (FirstName, Gender)
VALUES ('Kofi','M'),('Kwame','M'),('Kwaku','M'),('Yaw','M'),('Kojo','M'),('Kwabena','M'),('Kwesi','M'),
       ('Selasi','M'),('Elikem','M'),('Senyo','M'),('Ibrahim','M'),('Mohammed','M'),('Abdul','M'),('Nii','M'),
       ('Fiifi','M'),('Kweku','M'),('Edem','M'),('Mawuli','M'),('Issah','M'),('Yakubu','M'),
       ('Ama','F'),('Akosua','F'),('Adwoa','F'),('Abena','F'),('Akua','F'),('Yaa','F'),('Afua','F'),
       ('Esi','F'),('Efua','F'),('Dzifa','F'),('Enyonam','F'),('Fatima','F'),('Amina','F'),('Naa','F'),
       ('Adjoa','F'),('Esinam','F'),('Mansa','F'),('Ayishetu','F'),('Abla','F'),('Korkor','F');

DECLARE @Last TABLE (Idx INT IDENTITY(0,1) PRIMARY KEY, LastName VARCHAR(30) NOT NULL);
INSERT INTO @Last (LastName)
VALUES ('Mensah'),('Asante'),('Owusu'),('Boateng'),('Osei'),('Agyeman'),('Amoah'),('Appiah'),('Agbeko'),('Kpodo'),
       ('Tetteh'),('Quaye'),('Lamptey'),('Addo'),('Danso'),('Ofori'),('Adjei'),('Nkansah'),('Abubakar'),('Alhassan'),
       ('Iddrisu'),('Yeboah'),('Dery'),('Bawa'),('Gyamfi'),('Antwi'),('Sarpong'),('Kumah'),('Dogbe'),('Amegashie'),
       ('Ansah'),('Frimpong'),('Darko'),('Annan'),('Sackey'),('Kuffour'),('Bonsu'),('Akakpo'),('Seidu'),('Mahama');

DECLARE @FirstCount INT = (SELECT COUNT(*) FROM @First);
DECLARE @LastCount  INT = (SELECT COUNT(*) FROM @Last);

/* ---------- 1. Customers ---------- */
WITH Seeds AS
(
    SELECT n.N,
           util.fn_Rand(CONCAT('cust-first-',   n.N), @FirstCount) AS FirstIdx,
           util.fn_Rand(CONCAT('cust-last-',    n.N), @LastCount)  AS LastIdx,
           util.fn_Rand(CONCAT('cust-region-',  n.N), 100)         AS RegionRoll,
           util.fn_Rand(CONCAT('cust-region2-', n.N), 14)          AS RegionOther,
           util.fn_Rand(CONCAT('cust-net-',     n.N), 100)         AS NetRoll,
           util.fn_Rand(CONCAT('cust-kyc-',     n.N), 100)         AS KycRoll,
           util.fn_Rand(CONCAT('cust-reg-',     n.N), 2737)        AS RegDays,   -- 2019-01-01 .. 2026-06-30
           util.fn_Rand(CONCAT('cust-age-',     n.N), 45 * 365)    AS AgeDays
    FROM util.Numbers AS n
    WHERE n.N <= @CustomerCount
)
INSERT INTO core.Customer (FirstName, LastName, PhoneNumber, DateOfBirth, Gender, RegionID, NetworkID, KYCLevel, RegisteredOn)
SELECT f.FirstName,
       l.LastName,
       net.PhonePrefix + RIGHT(CONCAT('0000000', s.N * 7919), 7),                       -- unique 10-digit number
       DATEADD(DAY, -(19 * 365 + s.AgeDays), CAST('2019-01-01' AS DATE)),               -- always 19+ years before 2019
       f.Gender,
       CASE WHEN s.RegionRoll < 30 THEN 1
            WHEN s.RegionRoll < 50 THEN 2
            ELSE 3 + s.RegionOther END,
       net.NetworkID,
       CASE WHEN s.KycRoll < 45 THEN 1
            WHEN s.KycRoll < 85 THEN 2
            ELSE 3 END,
       DATEADD(DAY, s.RegDays, CAST('2019-01-01' AS DATE))
FROM Seeds AS s
JOIN @First AS f ON f.Idx = s.FirstIdx
JOIN @Last  AS l ON l.Idx = s.LastIdx
JOIN ref.Network AS net
  ON net.NetworkID = CASE WHEN s.NetRoll < 55 THEN 1
                          WHEN s.NetRoll < 80 THEN 2
                          ELSE 3 END
ORDER BY s.N;

/* ---------- 2. Wallets (one per customer) ---------- */
INSERT INTO core.Wallet (CustomerID, OpeningBalance, Balance, DailyLimit, Status, OpenedOn)
SELECT c.CustomerID,
       0,
       0,
       CASE c.KYCLevel WHEN 1 THEN 2000 WHEN 2 THEN 10000 ELSE 25000 END,
       'ACTIVE',
       c.RegisteredOn
FROM core.Customer AS c
ORDER BY c.CustomerID;

/* ---------- 3. Agents ---------- */
WITH Seeds AS
(
    SELECT n.N,
           util.fn_Rand(CONCAT('agent-last-',    n.N), @LastCount) AS LastIdx,
           util.fn_Rand(CONCAT('agent-sfx-',     n.N), 5)          AS Sfx,
           util.fn_Rand(CONCAT('agent-region-',  n.N), 100)        AS RegionRoll,
           util.fn_Rand(CONCAT('agent-region2-', n.N), 14)         AS RegionOther,
           util.fn_Rand(CONCAT('agent-open-',    n.N), 1800)       AS OpenDays
    FROM util.Numbers AS n
    WHERE n.N <= @AgentCount
)
INSERT INTO core.Agent (AgentCode, AgentName, RegionID, Town, OpenedOn)
SELECT CONCAT('AGT', RIGHT(CONCAT('0000', s.N), 4)),
       CONCAT(l.LastName, ' ', CHOOSE(s.Sfx + 1, 'Enterprise', 'Ventures', 'MoMo Point', 'Mobile Hub', 'Telecom Shop')),
       r.RegionID,
       r.Capital,
       DATEADD(DAY, s.OpenDays, CAST('2021-01-01' AS DATE))
FROM Seeds AS s
JOIN @Last AS l ON l.Idx = s.LastIdx
JOIN ref.Region AS r
  ON r.RegionID = CASE WHEN s.RegionRoll < 30 THEN 1
                       WHEN s.RegionRoll < 50 THEN 2
                       ELSE 3 + s.RegionOther END
ORDER BY s.N;

/* ---------- 4. Phones (one per wallet) and the trusted-device link ---------- */
INSERT INTO core.Device (Fingerprint, DeviceModel, FirstSeen)
SELECT LEFT(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT('device-', w.WalletID)), 2), 16),
       CHOOSE(util.fn_Rand(CONCAT('model-', w.WalletID), 6) + 1,
              'Tecno Spark 20', 'Infinix Hot 40', 'Samsung Galaxy A15', 'itel A70', 'Nokia 105 (USSD)', 'iPhone 13'),
       CAST(w.OpenedOn AS DATETIME2(0))
FROM core.Wallet AS w
ORDER BY w.WalletID;

INSERT INTO core.WalletDevice (WalletID, DeviceID, BoundOn)
SELECT w.WalletID, d.DeviceID, w.OpenedOn
FROM core.Wallet AS w
JOIN core.Device AS d
  ON d.Fingerprint = LEFT(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT('device-', w.WalletID)), 2), 16);

PRINT 'Customers, wallets, agents and phones created.';
SELECT 'Customers' AS WhatWasMade, COUNT(*) AS HowMany FROM core.Customer
UNION ALL SELECT 'Wallets',          COUNT(*) FROM core.Wallet
UNION ALL SELECT 'Agents',           COUNT(*) FROM core.Agent
UNION ALL SELECT 'Phones (devices)', COUNT(*) FROM core.Device
UNION ALL SELECT 'Trusted links',    COUNT(*) FROM core.WalletDevice;

SELECT KYCLevel, COUNT(*) AS Customers
FROM core.Customer
GROUP BY KYCLevel
ORDER BY KYCLevel;
GO
