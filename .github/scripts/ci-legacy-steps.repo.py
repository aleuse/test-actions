# Configuración de front para ci-legacy-steps.test.sh (canónico e idéntico en cada repo; ESTE archivo es propio de front y no está hash-gated).
# Base de comparación: origin/main. Con CI_PROFILE=legacy los pasos de ci.yml coinciden con main; cada pieza nueva obedece a la tabla de ci-profile.sh.
CONFIG = dict(
    workflow="ci.yml",
    baseline="git:origin/main:.github/workflows/ci.yml",
    machinery=["plan", "static", "ci-gate"],     # la maquinaria del flujo nuevo la cubre ci-yaml-parity.test.sh
    plan_job="plan",
    replaced=[("test-shards", "Run vitest shard"), ("test-shards", "pnpm exec vitest run --shard=${{ matrix.")],   # el paso de main (sin nombre; id = `run`[:40]) lo reemplaza «Run vitest shard»   # reemplaza al paso `pnpm exec vitest run --shard=…` de main (misma función, con reporters JUnit apagables)
    min_new_steps=1,
    pieces=[
        dict(label="secret_scan", piece="secret_scan", var="CI_SECRET_SCAN", targets=[("step", "lint", "Secret scan (gitleaks, commits del PR)")]),
        dict(label="audit_nightly", piece="audit_nightly", var="CI_AUDIT_NIGHTLY", targets=[("job", "ci-audit-nightly.yml", "audit"), ("job", "ci-alert.yml", "alert")]),
        # T-06: «Contract first» en lint solo corre con el flujo nuevo Y con `static` apagado (con static encendido ya lo hace ese job)
        dict(label="contract-first", piece="static", var="CI_STATIC", expect="not_legacy_and_off",
             targets=[("step", "lint", "Contract first (tipos contra swagger.yaml)"), ("step", "lint", "Contract first (manifest de fixtures)")]),
    ],
    never_on_push=[("step", "lint", "Secret scan (gitleaks, commits del PR)")],
)
