-- Runs once, when the database is created. Each service gets a password of its own.
\set auth_password `echo "$AUTH_DB_PASSWORD"`
\set rest_password `echo "$REST_DB_PASSWORD"`
ALTER USER supabase_auth_admin WITH PASSWORD :'auth_password';
ALTER USER authenticator WITH PASSWORD :'rest_password';
