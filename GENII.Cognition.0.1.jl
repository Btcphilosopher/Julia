
# ================================================================
#
# GENII CREATIVE ENGINE 0.1
# Independent Generative Cognition
#
# A subsystem for:
#   - Autonomous idea generation
#   - Curiosity-driven exploration
#   - Conceptual association
#   - Hypothesis generation
#   - Self-criticism
#   - Creative memory
#   - Internal goal selection
#
# Requires the previous GENII module.
#
# ================================================================

module GeniiCreative

using Random
using Statistics
using LinearAlgebra
using ..GENII

export CreativeEngine
export CreativeIdea
export CreativeGoal
export introduce_concept!
export create!
export explore!
export critique
export autonomous_step!
export creative_report
export run_creative_cycle!

# ================================================================
# 01. CREATIVE CONFIGURATION
# ================================================================

Base.@kwdef struct CreativeConfig

    imagination_temperature::Float64 = 0.9

    novelty_weight::Float64 = 0.35

    curiosity_weight::Float64 = 0.30

    usefulness_weight::Float64 = 0.20

    coherence_weight::Float64 = 0.15

    maximum_ideas::Int = 1000

    exploration_budget::Int = 5

    minimum_novelty::Float64 = 0.15

    reflection_enabled::Bool = true

end

# ================================================================
# 02. CONCEPTUAL MEMORY
# ================================================================

mutable struct Concept

    id::Int

    name::String

    description::String

    domain::String

    vector::Vector{Float32}

    associations::Vector{Int}

    exploration_count::Int

end

mutable struct ConceptMemory

    concepts::Vector{Concept}

    next_id::Int

end

ConceptMemory() = ConceptMemory(Concept[], 1)

function introduce_concept!(
    memory::ConceptMemory,
    name::String,
    description::String,
    domain::String,
    vector::Vector{Float32}
)

    concept = Concept(

        memory.next_id,

        name,

        description,

        domain,

        copy(vector),

        Int[],

        0

    )

    memory.next_id += 1

    push!(memory.concepts, concept)

    return concept.id

end

# ================================================================
# 03. CREATIVE IDEAS
# ================================================================

mutable struct CreativeIdea

    id::Int

    title::String

    description::String

    hypothesis::String

    originating_concepts::Vector{Int}

    novelty::Float64

    coherence::Float64

    usefulness::Float64

    criticism::String

    score::Float64

    verified::Bool

    created_at::Float64

end

# ================================================================
# 04. INTERNAL OBJECTIVES
# ================================================================

mutable struct CreativeGoal

    id::Int

    objective::String

    motivation::String

    priority::Float64

    completed::Bool

    attempts::Int

end

# ================================================================
# 05. INTERNAL CURIOSITY
# ================================================================

mutable struct CuriosityState

    novelty_drive::Float64

    uncertainty_drive::Float64

    discovery_drive::Float64

    exploration_drive::Float64

    current_focus::String

    generation::Int

end

function CuriosityState()

    return CuriosityState(

        0.8,

        0.7,

        0.9,

        0.6,

        "Explore conceptual possibilities",

        0

    )

end

function curiosity_score(
    state::CuriosityState,
    novelty::Float64,
    uncertainty::Float64,
    potential::Float64
)

    return (

        state.novelty_drive * novelty +

        state.uncertainty_drive * uncertainty +

        state.discovery_drive * potential

    ) / 3.0

end

# ================================================================
# 06. CREATIVE ENGINE
# ================================================================

mutable struct CreativeEngine

    core::GENII.GeniiEngine

    config::CreativeConfig

    concepts::ConceptMemory

    ideas::Vector{CreativeIdea}

    goals::Vector{CreativeGoal}

    curiosity::CuriosityState

    next_idea_id::Int

    next_goal_id::Int

    total_creations::Int

end

function CreativeEngine(
    core::GENII.GeniiEngine;
    config::CreativeConfig = CreativeConfig()
)

    return CreativeEngine(

        core,

        config,

        ConceptMemory(),

        CreativeIdea[],

        CreativeGoal[],

        CuriosityState(),

        1,

        1,

        0

    )

end

# ================================================================
# 07. CONCEPT ASSOCIATION
# ================================================================

function concept_similarity(
    a::Concept,
    b::Concept
)

    return GENII.cosine_similarity(
        a.vector,
        b.vector
    )

end

function find_associations(
    engine::CreativeEngine,
    concept::Concept;
    limit::Int = 5
)

    results = Tuple{Float64,Concept}[]

    for candidate in engine.concepts.concepts

        candidate.id == concept.id && continue

        score = concept_similarity(
            concept,
            candidate
        )

        push!(
            results,
            (score, candidate)
        )

    end

    sort!(
        results,
        by = first,
        rev = true
    )

    return results[1:min(limit, length(results))]

end

# ================================================================
# 08. CONCEPTUAL CROSSOVER
# ================================================================

"""
Combine concepts from potentially unrelated domains.

The generated association is a candidate for exploration,
not proof of a meaningful discovery.
"""

function crossover(
    engine::CreativeEngine
)

    concepts = engine.concepts.concepts

    length(concepts) < 2 && return nothing

    first_id = rand(1:length(concepts))

    first_concept = concepts[first_id]

    alternatives = [

        c for c in concepts

        if c.id != first_concept.id

    ]

    second_concept = rand(alternatives)

    first_concept.exploration_count += 1

    second_concept.exploration_count += 1

    return (

        first = first_concept,

        second = second_concept,

        similarity = concept_similarity(
            first_concept,
            second_concept
        )

    )

end

# ================================================================
# 09. NOVELTY ESTIMATION
# ================================================================

function estimate_novelty(
    engine::CreativeEngine,
    vector::Vector{Float32}
)

    if isempty(engine.ideas)

        return 1.0

    end

    similarities = Float64[]

    for idea in engine.ideas

        existing = GENII.encode(
            engine.core.encoder,
            idea.description
        )

        push!(

            similarities,

            Float64(
                GENII.cosine_similarity(
                    vector,
                    existing
                )
            )

        )

    end

    return clamp(
        1.0 - maximum(similarities),
        0.0,
        1.0
    )

end

# ================================================================
# 10. IDEA GENERATION
# ================================================================

"""
Generate a creative candidate from two concepts.

A language-model backend can replace this basic generator
with substantially richer generative output.
"""

function create!(
    engine::CreativeEngine,
    first::Concept,
    second::Concept
)

    title = first.name * " × " * second.name

    description = """

    Creative investigation:

    Domain A:
    $(first.domain)

    Concept A:
    $(first.description)

    Domain B:
    $(second.domain)

    Concept B:
    $(second.description)

    Investigate whether the principles of these
    concepts can be combined into a new system.

    """

    hypothesis = """

    A potential system could combine $(first.name)
    with $(second.name), transferring relevant
    principles from both conceptual domains.

    """

    vector = GENII.encode(
        engine.core.encoder,
        description
    )

    novelty = estimate_novelty(
        engine,
        vector
    )

    coherence = clamp(
        1.0 - abs(
            concept_similarity(first, second)
        ) * 0.25,
        0.0,
        1.0
    )

    usefulness = 0.5

    score = (

        engine.config.novelty_weight * novelty +

        engine.config.coherence_weight * coherence +

        engine.config.usefulness_weight * usefulness

    )

    idea = CreativeIdea(

        engine.next_idea_id,

        title,

        description,

        hypothesis,

        [first.id, second.id],

        novelty,

        coherence,

        usefulness,

        "Awaiting critical evaluation",

        score,

        false,

        time()

    )

    engine.next_idea_id += 1

    engine.total_creations += 1

    push!(
        engine.ideas,
        idea
    )

    if length(engine.ideas) >
        engine.config.maximum_ideas

        popfirst!(engine.ideas)

    end

    return idea

end

# ================================================================
# 11. INTERNAL CRITIC
# ================================================================

function critique(
    engine::CreativeEngine,
    idea::CreativeIdea
)

    criticism = String[]

    if idea.novelty < 0.2

        push!(
            criticism,
            "Idea may reproduce existing knowledge."
        )

    end

    if idea.coherence < 0.3

        push!(
            criticism,
            "Conceptual connection requires clarification."
        )

    end

    if idea.usefulness < 0.3

        push!(
            criticism,
            "Practical application is uncertain."
        )

    end

    if isempty(criticism)

        push!(
            criticism,
            "No immediate structural weakness detected. " *
            "Further testing is required."
        )

    end

    idea.criticism = join(
        criticism,
        " "
    )

    idea.score = (

        engine.config.novelty_weight * idea.novelty +

        engine.config.coherence_weight * idea.coherence +

        engine.config.usefulness_weight * idea.usefulness

    )

    return idea.criticism

end

# ================================================================
# 12. CREATIVE OBJECTIVE GENERATION
# ================================================================

function create_goal!(
    engine::CreativeEngine,
    objective::String,
    motivation::String;
    priority::Float64 = 0.5
)

    goal = CreativeGoal(

        engine.next_goal_id,

        objective,

        motivation,

        priority,

        false,

        0

    )

    engine.next_goal_id += 1

    push!(
        engine.goals,
        goal
    )

    return goal.id

end

# ================================================================
# 13. AUTONOMOUS EXPLORATION
# ================================================================

function explore!(
    engine::CreativeEngine
)

    pair = crossover(engine)

    isnothing(pair) && return nothing

    idea = create!(
        engine,
        pair.first,
        pair.second
    )

    critique(
        engine,
        idea
    )

    engine.curiosity.generation += 1

    engine.curiosity.current_focus = idea.title

    return idea

end

# ================================================================
# 14. SELF-DIRECTED OBJECTIVE SELECTION
# ================================================================

function select_goal(
    engine::CreativeEngine
)

    available = filter(
        goal -> !goal.completed,
        engine.goals
    )

    isempty(available) && return nothing

    sort!(
        available,
        by = x -> x.priority,
        rev = true
    )

    return first(available)

end

# ================================================================
# 15. AUTONOMOUS COGNITIVE STEP
# ================================================================

function autonomous_step!(
    engine::CreativeEngine
)

    goal = select_goal(engine)

    if isnothing(goal)

        return (

            status = "NO ACTIVE OBJECTIVE",

            idea = nothing,

            goal = nothing

        )

    end

    goal.attempts += 1

    engine.curiosity.current_focus =
        goal.objective

    idea = explore!(engine)

    isnothing(idea) && return (

        status = "INSUFFICIENT CONCEPTS",

        idea = nothing,

        goal = goal

    )

    # Reward exploratory diversity.
    # This is a heuristic, not proof of creativity.

    reward = curiosity_score(

        engine.curiosity,

        idea.novelty,

        1.0 - idea.coherence,

        idea.usefulness

    )

    goal.priority = clamp(
        goal.priority + 0.05 * reward,
        0.0,
        1.0
    )

    return (

        status = "CREATIVE EXPLORATION COMPLETE",

        goal = goal,

        idea = idea,

        motivation = reward

    )

end

# ================================================================
# 16. CREATIVE CYCLE
# ================================================================

function run_creative_cycle!(
    engine::CreativeEngine;
    steps::Int = 5
)

    results = []

    for iteration in 1:steps

        result = autonomous_step!(
            engine
        )

        push!(
            results,
            result
        )

        isnothing(result.idea) && break

    end

    return results

end

# ================================================================
# 17. CREATIVE MEMORY REPORT
# ================================================================

function creative_report(
    engine::CreativeEngine
)

    return (

        system = "GENII CREATIVE ENGINE",

        total_concepts =
            length(engine.concepts.concepts),

        total_ideas =
            length(engine.ideas),

        total_goals =
            length(engine.goals),

        total_creations =
            engine.total_creations,

        current_focus =
            engine.curiosity.current_focus,

        generation =
            engine.curiosity.generation,

        average_novelty =
            isempty(engine.ideas) ? 0.0 :
            mean(x.novelty for x in engine.ideas)

    )

end

end # module GeniiCreative

# ================================================================
# 18. CREATIVE SYSTEM INITIALISATION
# ================================================================

using .GeniiCreative

creative = CreativeEngine(genii)

# ================================================================
# 19. GIVE GENII INITIAL KNOWLEDGE
# ================================================================

concepts = [

    (
        "Evolution",
        "Adaptive systems change through selection.",
        "Biology"
    ),

    (
        "Neural Networks",
        "Networks learn representations from data.",
        "Computer Science"
    ),

    (
        "Markets",
        "Distributed participants allocate resources.",
        "Economics"
    ),

    (
        "Consciousness",
        "The study of subjective experience and awareness.",
        "Philosophy"
    ),

    (
        "Information Theory",
        "Mathematical analysis of information and uncertainty.",
        "Mathematics"
    ),

    (
        "Architecture",
        "Design of structures under constraints.",
        "Engineering"
    ),

    (
        "Music",
        "Organisation of sound, rhythm and harmony.",
        "Arts"
    ),

    (
        "Ecology",
        "Interactions between organisms and environments.",
        "Biology"
    )

]

for (name, description, domain) in concepts

    vector = GENII.encode(
        genii.encoder,
        description
    )

    introduce_concept!(
        creative.concepts,
        name,
        description,
        domain,
        vector
    )

end

# ================================================================
# 20. SET AN INTERNAL OBJECTIVE
# ================================================================

create_goal!(
    creative,
    "Investigate new relationships between " *
    "biological evolution and computational intelligence.",
    "Discover potentially useful adaptive architectures.",
    priority = 0.95
)

create_goal!(
    creative,
    "Explore relationships between " *
    "economics and distributed neural systems.",
    "Investigate alternative resource allocation mechanisms.",
    priority = 0.85
)

# ================================================================
# 21. START CREATIVE EXPLORATION
# ================================================================

println("\n===== GENII CREATIVE EXPLORATION =====")

results = run_creative_cycle!(
    creative;
    steps = 10
)

for result in results

    println("\nSTATUS: ", result.status)

    if !isnothing(result.idea)

        println(
            "IDEA: ",
            result.idea.title
        )

        println(
            "HYPOTHESIS: ",
            result.idea.hypothesis
        )

        println(
            "NOVELTY: ",
            result.idea.novelty
        )

        println(
            "CRITICISM: ",
            result.idea.criticism
        )

    end

end

# ================================================================
# 22. CREATIVE DIAGNOSTICS
# ================================================================

println("\n===== GENII CREATIVE REPORT =====")

println(
    creative_report(creative)
)

# ================================================================
# END GENII CREATIVE ENGINE 0.1
# ================================================================












# ================================================================
# GENII 0.2 — LLM-POWERED IMAGINATION
# ================================================================

"""
Use an actual foundation LLM to develop creative hypotheses
from internally selected concepts and objectives.
"""

function create_with_llm!(
    engine::CreativeEngine,
    backend::GENII.AbstractLLMBackend,
    goal::CreativeGoal,
    first::Concept,
    second::Concept
)

    prompt = """

    YOU ARE THE GENERATIVE COGNITION ENGINE OF GENII.

    You are conducting an independent intellectual investigation.

    CURRENT INTERNAL OBJECTIVE:
    $(goal.objective)

    MOTIVATION:
    $(goal.motivation)

    FIRST CONCEPT:
    $(first.name)
    $(first.description)
    Domain: $(first.domain)

    SECOND CONCEPT:
    $(second.name)
    $(second.description)
    Domain: $(second.domain)

    CREATIVE INSTRUCTIONS:

    1. Think beyond the obvious relationship between concepts.

    2. Identify unexpected connections.

    3. Develop an original conceptual proposition.

    4. Consider whether existing assumptions can be challenged.

    5. Construct at least one new hypothesis.

    6. Identify how the hypothesis could be tested.

    7. Identify potential weaknesses.

    8. Suggest a further intellectual direction.

    Do not simply summarise the supplied concepts.

    Produce a substantial piece of original intellectual work.

    Clearly distinguish speculation from established knowledge.

    """

    output = GENII.generate(
        backend,
        prompt
    )

    description = string(output)

    vector = GENII.encode(
        engine.core.encoder,
        description
    )

    novelty = estimate_novelty(
        engine,
        vector
    )

    idea = CreativeIdea(

        engine.next_idea_id,

        "Genii independent investigation " *
        string(engine.next_idea_id),

        description,

        "LLM-generated hypothesis requiring evaluation.",

        [first.id, second.id],

        novelty,

        0.5,

        0.5,

        "Awaiting independent verification.",

        novelty,

        false,

        time()

    )

    engine.next_idea_id += 1

    engine.total_creations += 1

    push!(
        engine.ideas,
        idea
    )

    critique(
        engine,
        idea
    )

    return idea

end

# ================================================================
# AUTONOMOUS IDEA GENERATION WITH LLM
# ================================================================

function autonomous_step!(
    engine::CreativeEngine,
    backend::GENII.AbstractLLMBackend
)

    goal = select_goal(engine)

    isnothing(goal) && return nothing

    pair = crossover(engine)

    isnothing(pair) && return nothing

    goal.attempts += 1

    idea = create_with_llm!(
        engine,
        backend,
        goal,
        pair.first,
        pair.second
    )

    engine.curiosity.generation += 1

    engine.curiosity.current_focus = idea.title

    return (

        goal = goal,

        idea = idea,

        status = "INDEPENDENT GENERATIVE INVESTIGATION"

    )

end

# ================================================================
# AUTONOMOUS CREATIVE LOOP
# ================================================================

function run_autonomous!(
    engine::CreativeEngine,
    backend::GENII.AbstractLLMBackend;
    steps::Int = 10
)

    results = []

    for iteration in 1:steps

        result = autonomous_step!(
            engine,
            backend
        )

        isnothing(result) && break

        push!(
            results,
            result
        )

    end

    return results

end

# ================================================================
# GENERATE A NEW INTERNAL OBJECTIVE
# ================================================================

function develop_new_objective!(
    engine::CreativeEngine,
    backend::GENII.AbstractLLMBackend
)

    isempty(engine.ideas) && return nothing

    previous = last(engine.ideas)

    prompt = """

    GENII INTERNAL REFLECTION

    Previous creative investigation:

    $(previous.description)

    Critical assessment:

    $(previous.criticism)

    Your task:

    Propose a new intellectual objective that follows
    naturally from this investigation.

    Do not merely repeat the previous objective.

    Identify an unexplored question or a new direction.

    Return:

    OBJECTIVE:
    A concise research objective.

    MOTIVATION:
    Why this investigation is worth pursuing.

    """

    result = string(
        GENII.generate(
            backend,
            prompt
        )
    )

    return create_goal!(
        engine,
        result,
        "Self-generated research direction";
        priority = 0.7
    )

end




