#pragma once

// Dev-only diagnostic: dump every reflected UFunction's native entry point as a
// module-relative RVA, so a HangWatchdog stack taken inside
// MotorTownServer-Win64-Shipping.exe (which ships no PDB) can be resolved to a
// function name.
//
// Dormant unless a request file exists next to the server logs
// (<MotorTown>/Saved/ServerLog/dump_native_funcs.request). Nothing in the normal
// server path creates that file, so release builds carry the code inert.
//
// Output: <MotorTown>/Saved/ServerLog/native_func_rvas.json, then the request
// file is renamed to .done so a restart does not re-dump.
void MaybeScheduleNativeFuncDump();
