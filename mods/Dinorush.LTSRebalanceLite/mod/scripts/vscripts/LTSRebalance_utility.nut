untyped
global function LTSRebalance_Init
global function LTSRebalance_Enabled
global function LTSRebalance_EnabledOnInit
global function RebalUtil_WaitBuffer

struct {
	bool ltsrebalance_enabled = false
} file

void function LTSRebalance_Init()
{
	// Rebalance enum is inverted so it is on by default
	AddPrivateMatchModeSettingEnum( "#MODE_SETTING_CATEGORY_PROMODE", "ltsrebalance_enable", [ "#SETTING_ENABLED", "#SETTING_DISABLED" ], "0" )
	AddPrivateMatchModeSettingEnum( "#MODE_SETTING_CATEGORY_PROMODE", "ltsrebalance_random_spawns", [ "#SETTING_ENABLED", "#SETTING_DISABLED" ], "0" )

	file.ltsrebalance_enabled = LTSRebalance_EnabledOnInit()

	#if SERVER
		if ( GAMETYPE == LAST_TITAN_STANDING && RandomFloat( 1.0 ) < 0.5 && GetCurrentPlaylistVarInt( "ltsrebalance_random_spawns", 0 ) == 0 )
			AddSpawnCallback( "info_spawnpoint_titan_start", LTSRebalance_FlipSpawns )

		if ( !file.ltsrebalance_enabled )
			return

		// The synced melee chooser for titans isn't created unless it's in an actual match
		try
		{
			AddSyncedMeleeServerCallback( GetSyncedMeleeChooser( "titan", "titan" ), LTSRebalance_FixTerminationBugs )
		}
		catch( error )
		{
		}

		AddSpawnCallback( "npc_titan", LTSRebalance_ApplyChanges )
		AddSoulTransferFunc( LTSRebalance_TransferSharedEnergy )
		AddCallback_OnPlayerRespawned( LTSRebalance_GiveWeaponMod )
	#endif
}

// For use in inits, when the file variable may not have been set yet
bool function LTSRebalance_EnabledOnInit()
{
	return GetCurrentPlaylistVarInt( "ltsrebalance_enable", 0 ) == 0
}

// For general use, since I dunno if getting the playlist var as many times as I need to is performant
bool function LTSRebalance_Enabled()
{
	return file.ltsrebalance_enabled
}

#if SERVER
void function LTSRebalance_GiveWeaponMod( entity player )
{
	player.GiveExtraWeaponMod( "LTSRebalance" )
}

// We have to delay this so map-specific spawn point editors can run their code first
void function LTSRebalance_FlipSpawns( entity spawn )
{
	thread LTSRebalance_FlipSpawnDelayed( spawn )
}

void function LTSRebalance_FlipSpawnDelayed( entity spawn )
{
	WaitEndFrame()
	if ( IsValid( spawn ) )
		SetTeam( spawn, TEAM_IMC + TEAM_MILITIA - spawn.GetTeam() )
}

void function LTSRebalance_ApplyChanges( entity titan )
{
	LTSRebalance_HandleAttachments( titan )

	entity soul = titan.GetTitanSoul()
	if ( SoulHasPassive( soul, ePassives.PAS_SCORCH_FIREWALL ) )
	{
		entity canister = titan.GetOffhandWeapon( OFFHAND_TITAN_CENTER )
		if ( canister.GetWeaponClassName() == "mp_titanability_slow_trap" )
			canister.AddMod( "LTSRebalance_pas_scorch_firewall" )
	}

	if ( SoulHasPassive( soul, ePassives.PAS_LEGION_GUNSHIELD ) )
	{
		entity gunshield = titan.GetOffhandWeapon( OFFHAND_LEFT )
		if ( gunshield.GetWeaponClassName() == "mp_titanability_gun_shield" )
			gunshield.AddMod( "LTSRebalance_pas_legion_gunshield" )
	}
}

void function LTSRebalance_HandleAttachments( entity titan )
{
	array<entity> weapons = titan.GetMainWeapons()
	weapons.extend( titan.GetOffhandWeapons() )

	string prefix = "LTSRebalance_"
	foreach ( weapon in weapons )
	{
		array<string> weaponMods = weapon.GetMods()
		array<string> globalMods = GetWeaponMods_Global( weapon.GetWeaponClassName() )
		for ( int i = weaponMods.len() - 1; i >= 0; i-- )
		{
			string rebalMod = prefix + weaponMods[i]
			if ( globalMods.contains( rebalMod ) )
			{
				weaponMods.remove( i )
				weaponMods.append( rebalMod )
			}
		}

		if ( weaponMods.contains( "LTSRebalance_arc_rounds" ) ) // Specific case for Aegis Monarch
			weaponMods.append( "LTSRebalance_base_arc_rounds" )

		if ( globalMods.contains( "LTSRebalance" ) ) // Adds base rebalancing to weapon
			weaponMods.append( "LTSRebalance" )

		weapon.SetMods( weaponMods )
		if( weapon.GetWeaponPrimaryClipCountMax() > 0 )
			weapon.SetWeaponPrimaryClipCount( weapon.GetWeaponPrimaryClipCountMax() )
	}
}

// We need to thread the shared energy transfer since the energy is set after transfer callbacks
void function LTSRebalance_TransferSharedEnergy( entity soul, entity destEnt, entity srcEnt )
{
	if ( IsValid( srcEnt ) )
    	thread TransferSharedEnergy_Think( destEnt, srcEnt )
}

void function TransferSharedEnergy_Think( entity destEnt, entity srcEnt )
{
	int energy = srcEnt.GetSharedEnergyCount()
	WaitEndFrame()
	if ( IsValid ( destEnt ) )
	{
		destEnt.TakeSharedEnergy( destEnt.GetSharedEnergyCount() )
    	destEnt.AddSharedEnergy( energy )
	}
}

// Fixes Tone Prime getting ammo set to 10 on termination, Ion Prime getting free laser core if the target disconnects, and Ion spending energy for termination Laser Shots
void function LTSRebalance_FixTerminationBugs( SyncedMeleeChooser actions, SyncedMelee action, entity player, entity target ) {
	player.EndSignal( "OnDestroy" )
	player.EndSignal( "OnDeath" )
	target.EndSignal( "OnDestroy" )

	entity weapon = player.GetMainWeapons().len() > 0 ? player.GetMainWeapons()[0] : null
	table startTable = {
		startWeapon = weapon
		startTime = Time()
		startAmmo = ( IsValid( weapon ) ? weapon.GetWeaponPrimaryClipCount() : 0 )
		startEnergy = player.GetSharedEnergyCount()
	}

	OnThreadEnd(
		function() : ( player, startTable )
		{
			if ( IsValid( player ) )
			{
				// Band-aid fix to fix Tone Prime ammo refill bug
				if( IsValid( startTable.startWeapon ) )
				{
					float ammoRegenRate = expect float( startTable.startWeapon.GetWeaponSettingFloat( eWeaponVar.regen_ammo_refill_rate ) )
					int expectedAmmo = int( startTable.startAmmo + ammoRegenRate * ( Time() - startTable.startTime ) )
					int newAmmo = minint( startTable.startWeapon.GetWeaponPrimaryClipCountMax(), expectedAmmo )
					startTable.startWeapon.SetWeaponPrimaryClipCount( newAmmo )
				}

				// Additional band-aid fix for Ion using energy for Laser Shot in terminations
				float energyRegenRate = player.GetSharedEnergyRegenRate()
				int expectedEnergy = int ( startTable.startEnergy + energyRegenRate * ( Time() - startTable.startTime ) )
				int newEnergy = minint( player.GetSharedEnergyTotal(), expectedEnergy )
				player.TakeSharedEnergy( player.GetSharedEnergyCount() )
				player.AddSharedEnergy( newEnergy )
			}

			if ( player.IsTitan() ) // Fix case where enemy leaves game during Ion prime termination
			{
				entity weapon = player.GetMainWeapons().len() > 0 ? player.GetMainWeapons()[0] : null
				if( IsValid( weapon ) )
					player.SetActiveWeaponByName( weapon.GetWeaponClassName() )
			}
		}
	)

	player.WaitSignal( "SyncedMeleeComplete" )
}
#endif

float function RebalUtil_WaitBuffer( float waitTime, float tickBuffer, string settingCheck = "" )
{
	// If setting isn't on, just do normal behavior
	if ( !LTSRebalance_Enabled() )
	{
		wait waitTime
		return tickBuffer
	}

	// If the time we wait is 0, simply return immediately without waiting (otherwise it must wait for next tick)
	float timeToWait = waitTime - tickBuffer
	if ( timeToWait <= 0 )
		return tickBuffer - waitTime
	
	float startTime = Time()
	wait timeToWait
	return Time() - startTime - waitTime + tickBuffer
}