# Secondmate memory compatibility

[Hindsight memory provisioning](hindsight-memory.md) is the current operator
owner for Firstmate homes, repositories, secondmates, and workers.

`bin/fm-secondmate-memory.sh` remains a compatibility entrypoint for the merged
legacy `config/secondmate-memory` contract. When `config/hindsight-memory` is
present, it delegates secondmate checks and gates to the shared provisioning
owner. Both declaration files present together are refused; follow the
[migration procedure](hindsight-memory.md#migrate-existing-homes) instead of
maintaining two policies.
