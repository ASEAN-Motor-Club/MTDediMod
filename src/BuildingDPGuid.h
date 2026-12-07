#pragma once

namespace BuildingDPGuid
{
    struct AuditStats
    {
        int synced = 0;
        int total = 0;
        int zero_guids = 0;
        int collisions = 0;
    };

    // Installs native ApplyBuildingStep + OnRep_BuildingGuid hooks so every
    // AMTBuilding ChildActorComponent AMTDeliveryPoint gets a persistent,
    // tier-safe per-building-instance GUID derived from Net_BuildingGuid
    // ({A, B, C, D + 3 + slotIdx}).
    // Disable via env MOD_BUILDING_DP_GUID_ENABLE=0.
    bool Install();
    void Uninstall();

    // Sweeps all live buildings and audits all live AMTDeliveryPoint instances
    // for zero or duplicate GUIDs. Safe to call on the game thread at runtime.
    AuditStats SyncAndAuditAll();
}
