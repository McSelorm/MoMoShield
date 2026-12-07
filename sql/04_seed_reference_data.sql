/*****************************************************************************************************************
NAME:    04_seed_reference_data.sql
PURPOSE: Fill the lookup tables: Ghana's 16 regions, three mobile money networks, transaction types and fraud rules.

MODIFICATION LOG:
Ver      Date        Author             Description
-----   ----------   ----------------   -------------------------------------------------------------------------------
1.0     12/07/2026   Selorm Ahiabor     1. Built this script for the MoMo Shield project.

RUNTIME: < 5 seconds

NOTES:
    The three networks (SikaPay, AkwaabaCash, KwikMoney) are made up on purpose. This project does not
    describe any real company. All people and numbers in this database are fake.
******************************************************************************************************************/

USE MoMoShield;
GO

INSERT INTO ref.Region (RegionID, RegionName, Capital)
VALUES ( 1, 'Greater Accra', 'Accra'),
       ( 2, 'Ashanti',       'Kumasi'),
       ( 3, 'Western',       'Sekondi-Takoradi'),
       ( 4, 'Western North', 'Sefwi Wiawso'),
       ( 5, 'Central',       'Cape Coast'),
       ( 6, 'Eastern',       'Koforidua'),
       ( 7, 'Volta',         'Ho'),
       ( 8, 'Oti',           'Dambai'),
       ( 9, 'Northern',      'Tamale'),
       (10, 'Savannah',      'Damongo'),
       (11, 'North East',    'Nalerigu'),
       (12, 'Upper East',    'Bolgatanga'),
       (13, 'Upper West',    'Wa'),
       (14, 'Bono',          'Sunyani'),
       (15, 'Bono East',     'Techiman'),
       (16, 'Ahafo',         'Goaso');

INSERT INTO ref.Network (NetworkID, NetworkName, PhonePrefix)
VALUES (1, 'SikaPay',     '024'),
       (2, 'AkwaabaCash', '020'),
       (3, 'KwikMoney',   '027');

INSERT INTO ref.TxnType (TxnTypeCode, TxnTypeName, Direction, FeeRatePct)
VALUES ('DEP', 'Cash-in at agent',     'IN',       0.00),
       ('WDL', 'Cash-out at agent',    'OUT',      1.00),
       ('P2P', 'Send money to person', 'TRANSFER', 0.50),
       ('BIL', 'Bill payment',         'OUT',      0.00),
       ('AIR', 'Airtime purchase',     'OUT',      0.00),
       ('MER', 'Merchant payment',     'OUT',      0.00);

INSERT INTO fraud.DetectionRule (RuleCode, RuleName, RuleLevel, Weight, Description)
VALUES ('R01', 'Velocity burst',          'TXN',    30, 'A wallet sends 10 or more transfers inside 60 minutes.'),
       ('R02', 'Night-time spike',        'TXN',    35, 'Between midnight and 4:59am a wallet sends GHS 1,000+ and at least 5 times its 30-day average.'),
       ('R03', 'Untrusted device',        'TXN',    30, 'GHS 1,000+ leaves a wallet from a phone that is not linked to that wallet.'),
       ('R04', 'Shared device',           'WALLET', 40, 'One phone is used by 4 or more different wallets.'),
       ('R05', 'Structuring',             'TXN',    35, '3+ transfers between GHS 1,800 and GHS 1,999.99 inside 24 hours - staying just under the GHS 2,000 review line.'),
       ('R06', 'Rapid pass-through',      'TXN',    45, 'A wallet receives GHS 500+ and moves 90% or more of it out within 30 minutes (money mule behaviour).'),
       ('R07', 'Agent round cash-outs',   'AGENT',  50, 'An agent books far more big round cash-outs (GHS 1,000+ in steps of 500) than other agents (z-score 3+).'),
       ('R08', 'Dormant wallet wakes up', 'TXN',    30, 'A wallet is quiet for 45+ days, then suddenly sends GHS 1,000+.');
GO

PRINT 'Reference data loaded.';
SELECT 'Regions' AS ListName, COUNT(*) AS RowsLoaded FROM ref.Region
UNION ALL SELECT 'Networks',          COUNT(*) FROM ref.Network
UNION ALL SELECT 'Transaction types', COUNT(*) FROM ref.TxnType
UNION ALL SELECT 'Fraud rules',       COUNT(*) FROM fraud.DetectionRule;
GO
