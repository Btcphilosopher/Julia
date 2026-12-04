
module AueromHybridFlight

export AircraftConfig, FlightState, ControllerState,
       allocate_lift, control_step, simulate

const G = 9.80665

# Aircraft configuration
Base.@kwdef struct AircraftConfig
    mass::Float64 = 18000.0

    # Maximum modelled vertical force (Newtons)
    rotor_capacity::Float64 = 240000.0
    auxiliary_capacity::Float64 = 45000.0

    # Relative energy costs for the conceptual allocator
    rotor_cost::Float64 = 1.0
    auxiliary_cost::Float64 = 4.0

    # Altitude controller gains (simulation parameters)
    kp::Float64 = 1.5
    kd::Float64 = 2.5
    ki::Float64 = 0.05
end

# Aircraft vertical state
Base.@kwdef mutable struct FlightState
    altitude::Float64 = 0.0
    vertical_velocity::Float64 = 0.0
    acceleration::Float64 = 0.0
end

# Controller memory
Base.@kwdef mutable struct ControllerState
    integral_error::Float64 = 0.0
    rotor_command::Float64 = 0.0
    auxiliary_command::Float64 = 0.0
end

# Allocate requested vertical force between systems
function allocate_lift(
    requested_force::Float64,
    config::AircraftConfig
)
    demand = clamp(
        requested_force,
        0.0,
        config.rotor_capacity + config.auxiliary_capacity
    )

    # Minimum-cost unconstrained allocation
    rotor_weight = 1.0 / config.rotor_cost
    aux_weight = 1.0 / config.auxiliary_cost

    rotor = demand * rotor_weight /
            (rotor_weight + aux_weight)

    auxiliary = demand - rotor

    # Apply system capacity constraints
    rotor = clamp(rotor, 0.0, config.rotor_capacity)
    auxiliary = clamp(
        auxiliary, 0.0, config.auxiliary_capacity
    )

    # Redistribute any unallocated force
    remaining = demand - rotor - auxiliary

    extra_rotor = min(
        remaining,
        config.rotor_capacity - rotor
    )
    rotor += extra_rotor
    remaining -= extra_rotor

    extra_aux = min(
        remaining,
        config.auxiliary_capacity - auxiliary
    )
    auxiliary += extra_aux

    return (
        rotor_force = rotor,
        auxiliary_force = auxiliary,
        achieved_force = rotor + auxiliary,
        force_error = demand - rotor - auxiliary
    )
end

# Main altitude and lift controller
function control_step(
    target_altitude::Float64,
    aircraft::FlightState,
    controller::ControllerState,
    config::AircraftConfig,
    dt::Float64
)
    # Altitude feedback
    error = target_altitude - aircraft.altitude

    controller.integral_error += error * dt

    # Required total vertical force
    desired_acceleration =
        config.kp * error -
        config.kd * aircraft.vertical_velocity +
        config.ki * controller.integral_error

    requested_force = config.mass *
        (G + desired_acceleration)

    # Hybrid lift allocation
    allocation = allocate_lift(
        requested_force, config
    )

    # Normalised conceptual actuator commands
    controller.rotor_command =
        allocation.rotor_force / config.rotor_capacity

    controller.auxiliary_command =
        allocation.auxiliary_force / config.auxiliary_capacity

    return allocation
end

# Simplified vertical dynamics simulation
function simulate(
    duration::Float64 = 30.0,
    target_altitude::Float64 = 100.0,
    dt::Float64 = 0.02
)
    config = AircraftConfig()
    aircraft = FlightState()
    controller = ControllerState()

    history = NamedTuple[]

    for time in 0.0:dt:duration

        allocation = control_step(
            target_altitude,
            aircraft,
            controller,
            config,
            dt
        )

        # Simplified Newtonian vertical dynamics
        total_force = allocation.achieved_force

        aircraft.acceleration =
            total_force / config.mass - G

        aircraft.vertical_velocity +=
            aircraft.acceleration * dt

        aircraft.altitude +=
            aircraft.vertical_velocity * dt

        push!(history, (
            time = time,
            altitude = aircraft.altitude,
            velocity = aircraft.vertical_velocity,
            rotor_force = allocation.rotor_force,
            auxiliary_force = allocation.auxiliary_force,
            rotor_command = controller.rotor_command,
            auxiliary_command = controller.auxiliary_command
        ))
    end

    return history
end

end


