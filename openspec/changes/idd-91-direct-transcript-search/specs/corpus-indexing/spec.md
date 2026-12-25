## REMOVED Requirements

### Requirement: The corpus is read and never written

**Reason**: The rule outlives the index and is restated in `retrieval` as "The corpus is opened for reading only".
**Migration**: None. The guard is the same.

### Requirement: The derived index is a pure derivative of the corpus

**Reason**: There is no derived index.
**Migration**: `retrieval`, "A query reads the transcripts directly and stores nothing".

### Requirement: Incremental builds resume from a verified prefix

**Reason**: Nothing is built, so nothing is resumed.
**Migration**: None.

### Requirement: The index declares its layout version and embedding revision

**Reason**: There is no index and no embedding.
**Migration**: None.

### Requirement: Chunk granularity is one conversation turn with full pointer metadata

**Reason**: A result is still one turn with its pointer; the chunk and its table are gone.
**Migration**: `retrieval`, "Every result carries the four-field pointer" and "Copies and repeated text take one result slot".

### Requirement: Hook-injected context never becomes a turn

**Reason**: The rule outlives the index.
**Migration**: `retrieval`, "Only conversation text and tool-call metadata can match".

### Requirement: Chunk-source counts are engine-maintained derived data

**Reason**: The table the counts describe is gone.
**Migration**: None.

### Requirement: The cursor-coverage gate reads structural counts

**Reason**: There are no cursors.
**Migration**: None.

### Requirement: A source file that disappears has its chunks invalidated

**Reason**: Nothing is remembered about a file, so nothing has to be invalidated. A deleted transcript is simply not found.
**Migration**: The setup instructions explain how to keep transcripts longer (`cleanupPeriodDays`).

### Requirement: An incomplete trailing record is re-read on the next scan

**Reason**: Every query reads the file as it is; an incomplete last line is complete the next time.
**Migration**: `retrieval`, "Only conversation text and tool-call metadata can match", scenario on half-written lines.

### Requirement: Turns with no text or only tool results produce no chunk

**Reason**: The rule outlives the index.
**Migration**: `retrieval`, "Only conversation text and tool-call metadata can match".

