{#
  Reusable grant patterns used by 04_access.sql. Object privileges always go to DATABASE
  ROLES inside the environment database; account roles only bundle those database roles and
  hold warehouse USAGE (database roles cannot hold warehouse privileges).
#}

{% macro schema_usage(db, schema, db_role) %}
GRANT USAGE ON SCHEMA {{db}}.{{schema}} TO DATABASE ROLE {{db}}.{{db_role}};
{% endmacro %}

{% macro table_read(db, schema, table, db_role) %}
GRANT SELECT ON TABLE {{db}}.{{schema}}.{{table}} TO DATABASE ROLE {{db}}.{{db_role}};
{% endmacro %}

{% macro table_load(db, schema, table, db_role) %}
GRANT INSERT, TRUNCATE ON TABLE {{db}}.{{schema}}.{{table}} TO DATABASE ROLE {{db}}.{{db_role}};
{% endmacro %}

{#
  A schema dbt builds into: dbt may create and replace tables and views, but the schema is
  managed access, so dbt (the object owner) can never grant on what it builds.
#}
{% macro dbt_build_schema(db, schema, db_role) %}
GRANT USAGE ON SCHEMA {{db}}.{{schema}} TO DATABASE ROLE {{db}}.{{db_role}};
GRANT CREATE TABLE, CREATE VIEW, CREATE DYNAMIC TABLE ON SCHEMA {{db}}.{{schema}} TO DATABASE ROLE {{db}}.{{db_role}};
{% endmacro %}

{#
  Read access on every current and future table and view in a schema (objects dbt builds).
  Requires FEATURE_RBAC_INHERITED_GRANTS = 'ENABLED' and MANAGE GRANTS on the deployer role
  (setup/00_bootstrap.sql). One inherited grant covers current and future objects without
  expanding per-object grants or using deprecated ON FUTURE grants.
#}
{% macro inherited_read(db, schema, db_role) %}
GRANT USAGE ON SCHEMA {{db}}.{{schema}} TO DATABASE ROLE {{db}}.{{db_role}};
GRANT INHERITED SELECT ON ALL TABLES IN SCHEMA {{db}}.{{schema}} TO DATABASE ROLE {{db}}.{{db_role}};
GRANT INHERITED SELECT ON ALL VIEWS IN SCHEMA {{db}}.{{schema}} TO DATABASE ROLE {{db}}.{{db_role}};
GRANT INHERITED SELECT ON ALL DYNAMIC TABLES IN SCHEMA {{db}}.{{schema}} TO DATABASE ROLE {{db}}.{{db_role}};
{% endmacro %}
