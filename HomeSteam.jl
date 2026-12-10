#!/usr/bin/env julia
# HomeSteam.jl
#
# Thermodynamic screening and operating-point optimizer for a small,
# closed-loop water/steam Rankine-cycle generator.
#
# IMPORTANT:
# - This is an engineering prototype, not a certified controller.
# - It uses CoolProp water/steam properties; do not replace these with
#   constant-property approximations for design decisions.
# - It optimizes steady-state net electric output over a grid of operating
#   pressures and turbine-inlet temperatures. It is not a safety system.
# - A low-temperature data-centre heat source may be unable to drive a
#   conventional steam cycle. The model deliberately reports infeasibility
#   rather than inventing electrical output.

using PythonCall
using Printf

const CP = pyimport("CoolProp.CoolProp")

# ----------------------------- Configuration -------------------------------

Base.@kwdef struct PlantConfig
    # Heat source (e.g. process water, hot exhaust, boiler loop)
    source_inlet_K::Float64 = 433.15       # 160 °C
    source_outlet_min_K::Float64 = 398.15  # 125 °C
    source_mass_flow_kg_s::Float64 = 2.0
    source_cp_J_kgK::Float64 = 4180.0
    hot_side_pinch_K::Float64 = 10.0

    # Condenser / heat sink
    sink_inlet_K::Float64 = 293.15         # 20 °C cooling water
    sink_pinch_K::Float64 = 8.0
    condenser_pressure_max_Pa::Float64 = 5.0e5

    # Turbomachinery and electrical train
    turbine_isentropic_eff::Float64 = 0.68
    pump_isentropic_eff::Float64 = 0.55
    generator_eff::Float64 = 0.94
    mechanical_eff::Float64 = 0.97
    turbine_mass_flow_max_kg_s::Float64 = 0.03

    # Operating limits
    boiler_pressure_min_Pa::Float64 = 1.2e5
    boiler_pressure_max_Pa::Float64 = 1.5e6
    min_turbine_exit_quality::Float64 = 0.88
    min_superheat_K::Float64 = 3.0
    max_turbine_inlet_K::Float64 = 650.0

    # Search resolution (increase for finer screening)
    boiler_pressure_points::Int = 36
    condenser_pressure_points::Int = 28
    inlet_temperature_points::Int = 20
end

# ------------------------------ Properties ---------------------------------

"CoolProp property call with explicit SI units."
function waterprop(output::String, key1::String, val1::Float64,
                   key2::String, val2::Float64)
    return Float64(CP.PropsSI(output, key1, val1, key2, val2, "Water"))
end

sat_temperature(P::Float64) =
    waterprop("T", "P", P, "Q", 0.0)

sat_pressure(T::Float64) =
    waterprop("P", "T", T, "Q", 0.0)

function safe_quality(P::Float64, h::Float64)
    # CoolProp returns Q=-1 outside the two-phase region.
    try
        return waterprop("Q", "P", P, "H", h)
    catch
        return -2.0
    end
end

# ----------------------------- Cycle model ---------------------------------

"""
Evaluate one steady-state Rankine-cycle operating point.

States:
  1 condenser outlet: saturated liquid
  2 pump outlet: compressed liquid (v*ΔP approximation)
  3 turbine inlet: superheated steam
  4 turbine outlet: actual expansion state

The heat source is represented by a finite thermal-capacity stream.
The model enforces a simple source-side pinch check and a minimum source
outlet temperature. Detailed heat-exchanger sizing is a later design task.
"""
function evaluate_point(cfg::PlantConfig, Pboiler::Float64,
                        Pcond::Float64, Tinlet::Float64)

    # Pressure ordering and property-domain checks
    if !(Pboiler > Pcond > 0.0)
        return nothing
    end

    Tsat_boiler = sat_temperature(Pboiler)
    Tsat_cond = sat_temperature(Pcond)

    # The source must be hotter than the boiling temperature by the pinch.
    if cfg.source_inlet_K < Tsat_boiler + cfg.hot_side_pinch_K
        return nothing
    end
    # The source must be able to leave above the boiling temperature + pinch.
    if cfg.source_outlet_min_K < Tsat_boiler + cfg.hot_side_pinch_K
        return nothing
    end
    # Condensing temperature must exceed cooling-medium inlet by its pinch.
    if Tsat_cond < cfg.sink_inlet_K + cfg.sink_pinch_K
        return nothing
    end
    if Tinlet < Tsat_boiler + cfg.min_superheat_K
        return nothing
    end
    if Tinlet > min(cfg.max_turbine_inlet_K,
                    cfg.source_inlet_K - cfg.hot_side_pinch_K)
        return nothing
    end

    try
        # State 1: saturated liquid leaving condenser
        h1 = waterprop("H", "P", Pcond, "Q", 0.0)
        rho1 = waterprop("D", "P", Pcond, "Q", 0.0)
        v1 = 1.0 / rho1

        # Pump: incompressible approximation, corrected for pump efficiency
        wp_ideal = v1 * (Pboiler - Pcond)  # J/kg
        wp = wp_ideal / cfg.pump_isentropic_eff
        h2 = h1 + wp

        # State 3: superheated turbine inlet
        h3 = waterprop("H", "P", Pboiler, "T", Tinlet)
        s3 = waterprop("S", "P", Pboiler, "T", Tinlet)
        q_in = h3 - h2
        q_in > 0 || return nothing

        # State 4s: isentropic expansion, then actual turbine expansion
        h4s = waterprop("H", "P", Pcond, "S", s3)
        h4 = h3 - cfg.turbine_isentropic_eff * (h3 - h4s)
        wt = h3 - h4
        wt > 0 || return nothing

        x4 = safe_quality(Pcond, h4)
        # Reject wet exhaust below the specified quality. Q=-1 is superheated.
        if 0.0 <= x4 < cfg.min_turbine_exit_quality
            return nothing
        end
        x4 == -2.0 && return nothing

        # Available source heat, capped by the specified minimum outlet temp.
        Qsource = cfg.source_mass_flow_kg_s * cfg.source_cp_J_kgK *
                  (cfg.source_inlet_K - cfg.source_outlet_min_K)
        Qsource > 0 || return nothing

        # Heat available per second limits working-fluid flow.
        m_thermal = Qsource / q_in
        m_steam = min(m_thermal, cfg.turbine_mass_flow_max_kg_s)
        m_steam > 0 || return nothing

        Qboiler = m_steam * q_in
        Wturbine = m_steam * wt
        Wpump = m_steam * wp

        # Electrical output after mechanical and generator losses
        Pgross_electric = Wturbine * cfg.mechanical_eff * cfg.generator_eff
        Ppump_electric = Wpump / cfg.generator_eff
        Pnet = Pgross_electric - Ppump_electric
        Pnet > 0 || return nothing

        # Heat rejected at condenser; potentially useful for space/water heating.
        Qcondenser = m_steam * (h4 - h1)

        return (
            net_electric_W = Pnet,
            gross_electric_W = Pgross_electric,
            turbine_shaft_W = Wturbine,
            pump_electric_W = Ppump_electric,
            thermal_input_W = Qboiler,
            source_available_W = Qsource,
            condenser_heat_W = Qcondenser,
            steam_flow_kg_s = m_steam,
            boiler_pressure_bar = Pboiler / 1e5,
            condenser_pressure_bar = Pcond / 1e5,
            turbine_inlet_C = Tinlet - 273.15,
            boiler_saturation_C = Tsat_boiler - 273.15,
            condenser_saturation_C = Tsat_cond - 273.15,
            exhaust_quality = x4,
            cycle_efficiency = Pnet / Qboiler,
            source_heat_utilization = Qboiler / Qsource
        )
    catch err
        # Property calls can fail near saturation boundaries; skip that point.
        return nothing
    end
end

# ------------------------------ Optimizer ----------------------------------

"""
Grid-search optimizer. Logarithmic pressure grids resolve low-pressure
micro-cycle operation more evenly than linear grids. The best feasible
steady-state point maximizes net electrical output.
"""
function optimize_homesteam(cfg::PlantConfig)
    # Minimum condenser pressure from sink temperature + pinch.
    Pcond_min = sat_pressure(cfg.sink_inlet_K + cfg.sink_pinch_K)
    Pcond_max = min(cfg.condenser_pressure_max_Pa,
                    0.95 * cfg.boiler_pressure_max_Pa)

    Pcond_min < Pcond_max ||
        error("No feasible condenser-pressure interval. Check sink temperature and limits.")

    Pboiler_grid = exp.(range(log(cfg.boiler_pressure_min_Pa),
                              log(cfg.boiler_pressure_max_Pa),
                              length=cfg.boiler_pressure_points))
    Pcond_grid = exp.(range(log(Pcond_min), log(Pcond_max),
                            length=cfg.condenser_pressure_points))

    best = nothing
    tested = 0
    feasible = 0

    for Pcond in Pcond_grid
        for Pboiler in Pboiler_grid
            Pboiler > Pcond * 1.15 || continue

            Tsat = sat_temperature(Pboiler)
            Tmax = min(cfg.max_turbine_inlet_K,
                       cfg.source_inlet_K - cfg.hot_side_pinch_K)
            Tmin = Tsat + cfg.min_superheat_K
            Tmin <= Tmax || continue

            Tgrid = range(Tmin, Tmax, length=cfg.inlet_temperature_points)
            for Tin in Tgrid
                tested += 1
                result = evaluate_point(cfg, Pboiler, Pcond, Tin)
                result === nothing && continue
                feasible += 1

                if best === nothing ||
                   result.net_electric_W > best.net_electric_W
                    best = result
                end
            end
        end
    end

    return (best=best, tested=tested, feasible=feasible)
end

# ------------------------------ Reporting ----------------------------------

function report_result(result, cfg::PlantConfig)
    println("\n========== HOMESTEAM OPERATING-POINT OPTIMIZER ==========")
    @printf("Heat source inlet:             %7.2f °C\n", cfg.source_inlet_K - 273.15)
    @printf("Heat source minimum outlet:    %7.2f °C\n", cfg.source_outlet_min_K - 273.15)
    @printf("Cooling sink inlet:            %7.2f °C\n", cfg.sink_inlet_K - 273.15)
    @printf("Search points tested:          %d\n", result.tested)
    @printf("Feasible points:               %d\n", result.feasible)

    if result.best === nothing
        println("\nNO FEASIBLE STEAM-CYCLE OPERATING POINT FOUND.")
        println("The source may be too cool, the sink too warm, or constraints too tight.")
        println("For low-grade data-centre heat, evaluate an ORC, heat pump,")
        println("or direct heat-reuse system instead of assuming steam generation.")
        return
    end

    b = result.best
    println("\n--- Best feasible steady-state point ---")
    @printf("Net electrical output:         %9.1f W (%0.3f kW)\n",
            b.net_electric_W, b.net_electric_W / 1000)
    @printf("Gross electrical output:       %9.1f W\n", b.gross_electric_W)
    @printf("Pump electrical demand:        %9.1f W\n", b.pump_electric_W)
    @printf("Thermal input to cycle:        %9.1f W\n", b.thermal_input_W)
    @printf("Condenser heat rejected:       %9.1f W\n", b.condenser_heat_W)
    @printf("Working-fluid flow:            %9.5f kg/s\n", b.steam_flow_kg_s)
    @printf("Boiler pressure:               %9.3f bar\n", b.boiler_pressure_bar)
    @printf("Condenser pressure:            %9.4f bar\n", b.condenser_pressure_bar)
    @printf("Turbine inlet temperature:     %9.2f °C\n", b.turbine_inlet_C)
    @printf("Boiler saturation temperature: %9.2f °C\n", b.boiler_saturation_C)
    @printf("Condenser saturation temp.:    %9.2f °C\n", b.condenser_saturation_C)
    @printf("Turbine exhaust quality:       %9.4f (Q=-1 means superheated)\n",
            b.exhaust_quality)
    @printf("Net cycle efficiency:          %9.2f %%\n", 100b.cycle_efficiency)
    @printf("Source heat utilization:       %9.2f %%\n", 100b.source_heat_utilization)
    @printf("Energy at 24 h steady runtime: %9.2f kWh/day\n",
            b.net_electric_W * 24 / 1000)
    println("\nNOTE: These are model estimates, not guaranteed product ratings.")
end

# ------------------------------ Example run --------------------------------

if abspath(PROGRAM_FILE) == @__FILE__
    # Change these values to represent the measured installation.
    #
    # For a data centre, use measured hot-water supply/return temperatures,
    # flow rate, and cooling-water conditions. A 45–65 °C source will
    # generally fail the conventional steam-cycle pinch/boiling checks.
    cfg = PlantConfig(
        source_inlet_K = 433.15,          # 160 °C illustrative source
        source_outlet_min_K = 398.15,     # 125 °C
        source_mass_flow_kg_s = 2.0,
        sink_inlet_K = 293.15,            # 20 °C
        turbine_mass_flow_max_kg_s = 0.03
    )

    result = optimize_homesteam(cfg)
    report_result(result, cfg)
end
