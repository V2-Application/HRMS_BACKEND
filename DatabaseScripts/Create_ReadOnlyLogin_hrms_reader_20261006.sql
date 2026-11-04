/*
    Create_ReadOnlyLogin_hrms_reader_20261006.sql

    Creates a read-only SQL login so the sync job on the other server can stop using sa / sa_hrms.

    WHAT IT GRANTS
        Server   : CONNECT SQL only (no sysadmin, no server roles)
        HRMS DB  : db_datareader  -> SELECT on every table/view
                   db_denydatawriter -> explicitly blocks INSERT/UPDATE/DELETE even if
                                        someone later adds it to another role by mistake
        No EXECUTE, no DDL, no access to any other database.

    BEFORE RUNNING
        Replace <STRONG_PASSWORD_HERE> (16+ chars). Don't commit the real password to git.
        Run as a sysadmin on 192.168.151.28\hrms.

    SAFETY
        Creates one login + one user. Each step is guarded by IF NOT EXISTS.
        No existing login, user or data is changed.

    ROLLBACK
        USE HRMS;  DROP USER hrms_reader;
        USE master; DROP LOGIN hrms_reader;
*/

USE master;
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'hrms_reader')
BEGIN
    CREATE LOGIN hrms_reader
        WITH PASSWORD = N'<STRONG_PASSWORD_HERE>',
             DEFAULT_DATABASE = HRMS,
             CHECK_POLICY = ON,
             CHECK_EXPIRATION = OFF;
    PRINT 'Login hrms_reader created.';
END
ELSE PRINT 'Login hrms_reader already exists -- skipped.';
GO

USE HRMS;
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'hrms_reader')
BEGIN
    CREATE USER hrms_reader FOR LOGIN hrms_reader;
    PRINT 'User hrms_reader created in HRMS.';
END
ELSE PRINT 'User hrms_reader already exists in HRMS -- skipped.';

ALTER ROLE db_datareader     ADD MEMBER hrms_reader;
ALTER ROLE db_denydatawriter ADD MEMBER hrms_reader;
GO

-- verify: expect is_sysadmin = 0, roles = db_datareader,db_denydatawriter
SELECT  sp.name,
        is_sysadmin = IS_SRVROLEMEMBER('sysadmin', sp.name),
        db_roles = STUFF((SELECT ',' + r.name
                          FROM sys.database_role_members rm
                          JOIN sys.database_principals r ON r.principal_id = rm.role_principal_id
                          WHERE rm.member_principal_id = dp.principal_id
                          FOR XML PATH('')), 1, 1, '')
FROM    sys.server_principals sp
JOIN    HRMS.sys.database_principals dp ON dp.sid = sp.sid
WHERE   sp.name = N'hrms_reader';
