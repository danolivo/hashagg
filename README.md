# hashagg

A PostgreSQL extension that hashes table rows so that two copies of a table (two nodes of a cluster, a primary and a replica, a table before and after a migration) can be compared block by block.

```sql
CREATE EXTENSION hashagg;

-- one hash per block of 10 000 rows
SELECT id / 10000 AS block, multiset_hash(id, name, balance)
FROM accounts GROUP BY 1;
```

Run the same query on both sides and compare the results.

## Functions

| function | result |
|---|---|
| `row_hash(VARIADIC "any")` | `bigint`: the hash of one row |
| `multiset_hash(VARIADIC "any")` | aggregate, `bytea` of 32 bytes: the hash of a set of rows |
| `hash_format_version()` | `integer`: the version of the hash formula |

Rows whose values have equal `value::text` should give equal hashes. The functions keep the safe half of this rule: equal hashes always mean equal texts. Different hashes can also come from equal values stored in different bytes (see below); the caller decides what to do with them.

`multiset_hash` does not depend on the order of rows. It counts a row that appears twice two times, so equal rows do not cancel each other out. It has a combine function (parallel and partial aggregation, also with `GROUP BY`) and an inverse transition function (a moving window frame does not hash the whole frame again). No input rows give 32 zero bytes.

## How values are hashed

How an argument is hashed depends on its type only.

| types | hashed as |
|---|---|
| text, varchar, bpchar, bytea, numeric, inet, cidr | the bytes of the value after detoast |
| name | the bytes before the first zero byte |
| int2, int4, int8, float4, float8, bool, date, time, money, timestamp, timestamptz, interval, uuid, macaddr, macaddr8 | the bytes of the value |
| any other type (enums, composites, arrays, jsonb, geometric types, ranges, types of extensions) | the bytes of `value::text`, found in the same way as the parser finds the cast to text |

A domain is hashed as its base type. The bytes of the types in the last row can hold cluster-local OIDs (enums) or data that is not a part of the value (array NULL bitmaps, record type ids), so they are hashed through their text.

The bytes are hashed as they come, with no conversion. Equal bytes of a type mean an equal value and so an equal text, so equal hashes never hide a difference that `value::text` would show. The other way is not true: one value can be stored in different bytes. Then the hashes differ while the texts are equal:

* a numeric NaN written by PostgreSQL 13 or older has a 4-byte header, the new one has 2 bytes; numeric values written before 9.1 have the long header. `pg_upgrade` keeps such values, while a copy made by logical replication or by `pg_restore` holds the new format;
* a float NaN computed by the server (`'Infinity' - 'Infinity'`) has other bits than the input `'NaN'`;
* `char(3)` and `char(5)` pad `'a'` with a different number of spaces;
* `7::int4` and `7::int8` have different lengths;
* timestamp `2026-01-01 00:00` and timestamptz `2026-01-01 00:00+00` have the same bytes when `TimeZone` is UTC, but different texts: values of different types must not be compared by their bytes.

Such a difference is a signal for the caller. It can pass `value::text`, cast to a common type (`col::int8`), or rewrite the old data.

Other things to know:

* The hash of a type hashed by its bytes does not depend on `DateStyle`, `IntervalStyle`, `TimeZone` or `lc_monetary`. The text of other types may depend on them, so use the same settings on all sides.
* The text of strings is taken in the server encoding. To compare a node with another encoding, pass `convert_to(col::text, 'UTF8')` on that node: text and bytea are hashed by the same formula, so this gives the same hash as `col` on a UTF8 node.
* Fixed-length values are read in host byte order, so their hashes are comparable between servers of the same byte order.

## Formula

For argument `i` (counted from 1), a NULL gives the constant `M(i)` (splitmix64 of `i`); a value with bytes `x` gives `hash_bytes_extended(x, i)`.

```
row_hash      = hashint8extended(V, h_1 # h_2 # ... # h_n),  V = hash_format_version()
multiset_hash = sha256(convert_to(count(*)::text || ',' || sum(row_hash)::text, 'UTF8'))
```

For text, varchar, name and the types hashed through their text, `h_i = hashtextextended(a::text COLLATE "C", i)`; for bytea, `h_i = hash_record_extended(ROW(a), i)`. When all arguments are of these types, the same values come from SQL, so a server without the extension can compute them:

```sql
hashint8extended(1,
    COALESCE(hashtextextended(a::text COLLATE "C", 1), -2152535657050944081) #
    COALESCE(CASE WHEN b IS NOT NULL THEN hash_record_extended(ROW(b), 2) END,
             7960286522194355700))      -- b is bytea
```

## Performance

One block of 100 000 rows read by the primary key, PostgreSQL 18.7, one backend, data in shared buffers:

| table | read the rows | the hash in SQL (text of every column) | `multiset_hash` |
|---|---:|---:|---:|
| 3 columns (bigint, int, text) | 7.3 ms | 16.9 ms | 10.8 ms |
| 24 columns of mixed types, 650 bytes per row | 40.3 ms | 223 ms | 118 ms |

## Building and testing

```sh
make USE_PGXS=1 PG_CONFIG=/path/to/pg_config
make USE_PGXS=1 PG_CONFIG=/path/to/pg_config install
make USE_PGXS=1 PG_CONFIG=/path/to/pg_config installcheck
```

The extension also builds inside a source tree as `contrib/hashagg` (make only). It needs a compiler with a 128-bit integer type. It is written for PostgreSQL 15 and later and has been tested with 18. The regression test pins two hash values and builds old numeric formats by hand, so it expects a little-endian host.

## Limitations

* An explicit `VARIADIC` array is rejected.
* The hash is meant to find accidental differences. It is not a cryptographic commitment: the row hash has 64 bits.
