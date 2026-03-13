# Architecture

```text
                +---------------------------+
                |         Superset          |
                |  SQL Lab + Dashboards     |
                +------------+--------------+
                             |
                             | Trino SQL
                             v
                    +--------+--------+
                    |      Trino      |
                    |  Query Gateway  |
                    +---+---------+---+
                        |         |
         +--------------+         +-------------------+
         |                                    |       |
         v                                    v       v
 +-------+--------+                   +-------+---+ +----------------+
 |    MongoDB     |                   | PostgreSQL | | Hive Catalog   |
 | (doc workload) |                   | (relational)| | on S3/MinIO    |
 +----------------+                   +-----------+ +----------------+
```

## Design intent

- Use Trino as a single SQL control plane across heterogeneous systems.
- Keep source systems independent and query federation explicit.
- Serve BI users through Superset using Trino-backed connections.
