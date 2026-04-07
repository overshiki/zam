# AI Usage Statement

This project was developed through a collaborative human-AI workflow with clear separation of responsibilities.

## Division of Labor

### Human Responsibilities

**Architecture & Design**
- Defined the overall project goal: a verified ML-to-ZAM compiler with multiple runtime implementations
- Researched and selected the ZINC Abstract Machine and Caml Light 0.75 as the foundational technology
- Designed the three-runtime verification strategy (Haskell reference model + Rust implementation + C reference)
- Made structural decisions: monorepo layout, package boundaries, publishing strategy

**Documentation Planning & Abstraction**
- Planned document structure and determined what each document should cover
- Proposed high-level outline and key messages for README, devlogs, and technical reports
- Abstracted complex implementation details into clear, human-readable explanations
- Defined the narrative and pedagogical flow for each document

**Test Design**
- Designed strict differential testing methodology across all three runtimes
- Defined test coverage requirements (unit tests, integration tests, stochastic testing)
- Specified correctness criteria and expected results for each test case
- Reviewed and validated test outcomes

**Code Review & Learning**
- Reviewed all AI-generated code for correctness, style, and alignment with project goals
- Identified semantic mismatches (e.g., CONSTBYTE re-encoding bug) through careful analysis
- Learned from the implementation to deepen understanding of ZAM semantics
- Made final decisions on trade-offs and architectural changes

### AI Responsibilities

**Implementation Planning**
- Broken down high-level human requirements into specific implementation tasks
- Researched existing codebases and documentation to inform implementation choices
- Proposed implementation approaches with trade-off analysis

**Code Implementation**
- Implemented the Haskell compiler frontend (lexer, parser, AST, emitter)
- Implemented the Haskell runtime model (interpreter, value representation, heap, stacks)
- Implemented the Rust runtime from scratch (interpreter core, value system, opcode dispatch)
- Ported and integrated the Caml Light 0.75 C runtime
- Refactored and reorganized codebase as requirements evolved

**Test Execution & Maintenance**
- Implemented all unit tests and differential test infrastructure
- Executed test suites and reported results
- Updated tests when semantics changed (e.g., Caml Light constant encoding fix)
- Maintained test scripts and documentation

**Documentation Details**
- Supplied detailed technical content, implementation notes, and code examples
- Fleshed out human-provided outlines with concrete details, data, and analysis
- Updated documentation to reflect code changes
- Generated performance benchmarks, test reports, and comparison tables based on raw data

## Workflow Pattern

### Code Development

```
Human: Define goal and constraints
    ↓
AI: Research and propose implementation plan
    ↓
Human: Approve plan or request revisions
    ↓
AI: Implement and test
    ↓
Human: Review, identify issues, request fixes
    ↓
AI: Fix and re-test
    ↓
Human: Learn from the result, iterate on design
```

### Documentation

```
Human: Plan document structure and key messages
    ↓
Human: Propose outline and narrative flow
    ↓
AI: Supply detailed content, examples, and data
    ↓
Human: Review for clarity and accuracy
    ↓
AI: Revise based on feedback
    ↓
Human: Final polish and publication
```

## Verification

All AI-generated code was reviewed by the human developer. Critical bugs in both human understanding and AI implementation were caught through this review process:

- The CONSTBYTE semantics mismatch was identified by human analysis of differential test results
- The CUR offset bug was found through trace comparison
- Rust runtime bugs were identified by comparing Haskell (correct) vs Rust (incorrect) outputs
- The Rust `LET` environment-binding-order bug was diagnosed by the human through analysis of three differential test failures (`arith.ml`, `ifelse.ml`, `compare.ml`), pinpointing the root cause: Rust was appending to the environment (`push`) while Caml Light/Haskell prepend (`accu : env`), reversing `ACCn` indices
