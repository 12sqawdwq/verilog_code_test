#!/bin/sh
# Lay out the module with OpenROAD in Docker and refresh pnr/results. Takes about a minute.
set -e
cd "$(dirname "$0")/.."
image=openroad/orfs:26Q4-930-g1c2948c95
out=$(mktemp -d)
chmod 777 "$out"
docker run --rm -v "$PWD":/work:ro -v "$out":/out "$image" bash -c '
    set -e
    trap "chmod -R a+rwX /out" EXIT
    cd /OpenROAD-flow-scripts && source ./env.sh && cd flow
    make DESIGN_CONFIG=/work/pnr/config.mk WORK_HOME=/out > /out/flow.log 2>&1 || { tail -30 /out/flow.log; exit 1; }
    export LIB=$PWD/platforms/nangate45/lib/NangateOpenCellLibrary_typical.lib
    export RESULTS=/out/results/nangate45/axi_stream_insert_header/base
    cp $LIB /out/cells.lib
    openroad -exit /work/pnr/export.tcl > /out/export.log'
sed -n '/REPORT BEGIN/,/REPORT END/p' "$out/export.log" | sed '/^REPORT/d' > pnr/results/timing.txt
python3 pnr/to_sim.py "$out/raw.v" "$out/raw.sdf" "$out/cells.lib" pnr/results
cp "$out"/results/nangate45/axi_stream_insert_header/base/6_final.gds pnr/results/layout.gds
echo "Flow output kept in $out"
