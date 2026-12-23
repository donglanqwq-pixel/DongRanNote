# SQLite 3.54.1

Unmodified `sqlite3.c` and `sqlite3.h` from the official amalgamation:

- Version: 3.54.1 (`SQLITE_VERSION_NUMBER` 3054001)
- Download index: https://www.sqlite.org/download.html
- Source archive: https://www.sqlite.org/2026/sqlite-amalgamation-3540100.zip
- License / public-domain dedication: https://www.sqlite.org/copyright.html

The original public-domain notice is retained at the start of both source files.
SQLite's deliverable code is in the public domain. This directory adds no changes
to the upstream C source or header. Compile the amalgamation as C, then link it
into the optional native storage module; lightweight targets need not link SQLite.

The standalone journal check uses `SQLITE_THREADSAFE=1`,
`SQLITE_OMIT_LOAD_EXTENSION`, `SQLITE_DEFAULT_SYNCHRONOUS=2`,
`SQLITE_DEFAULT_WAL_SYNCHRONOUS=2` and `SQLITE_DQS=0`. Journal code explicitly
configures new dedicated databases as WAL/FULL and rejects weakened existing
connection durability before writing. These checks do not establish physical
power-loss behavior on a particular filesystem or storage device.
