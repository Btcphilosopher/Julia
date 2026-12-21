1. Installation and project initialisation
Create a Julia project named aardvark_neural.

Install the following packages:
using Pkg

Pkg.add([
    "Flux",
    "Zygote",
    "Optimisers",
    "NNlib",
    "CUDA",
    "Adapt",
    "JSON3",
    "ProgressMeter",
    "BenchmarkTools",
    "MLUtils",
    "DataFrames",
    "Statistics",
    "LinearAlgebra",
    "Random"
])

2. Main architecture
Create src/AardvarkNeural.jl.
module AardvarkNeural

using LinearAlgebra
using Statistics
using Random
using Serialization
using Dates
using Printf

using Flux
using Zygote
using Optimisers
using NNlib

include("Core/Configuration.jl")
include("Core/Numerics.jl")
include("Core/Initialisation.jl")

include("Tokenizer/ByteTokenizer.jl")

include("Architecture/Embeddings.jl")
include("Architecture/RoPE.jl")
include("Architecture/Normalization.jl")
include("Architecture/Attention.jl")
include("Architecture/FeedForward.jl")
include("Architecture/Transformer.jl")

include("Learning/Loss.jl")
include("Learning/Optimizer.jl")

include("Data/Dataset.jl")
include("Data/Batching.jl")

include("Training/Trainer.jl")
include("Training/Checkpoint.jl")

include("Inference/Sampling.jl")
include("Inference/Generation.jl")

include("Evaluation/Metrics.jl")

export NeuralConfig
export AardvarkLLM
export ByteTokenizer
export encode
export decode
export forward
export language_loss
export train!
export generate
export save_checkpoint
export load_checkpoint
export evaluate
export parameter_count

end

3. Neural configuration system
Core/Configuration.jl
Base.@kwdef struct NeuralConfig

    model_name::String = "AARDVARK-NEURAL"

    vocab_size::Int = 258

    hidden_size::Int = 512

    intermediate_size::Int = 1376

    num_layers::Int = 12

    num_heads::Int = 8

    num_kv_heads::Int = 8

    max_sequence_length::Int = 4096

    dropout::Float32 = 0.0f0

    rms_epsilon::Float32 = 1f-6

    rope_theta::Float32 = 10000f0

    learning_rate::Float32 = 3f-4

    weight_decay::Float32 = 0.01f0

    batch_size::Int = 8

    gradient_clip::Float32 = 1.0f0

    epochs::Int = 10

    seed::Int = 42

end


function validate_config(config::NeuralConfig)

    @assert config.hidden_size % config.num_heads == 0

    @assert config.num_heads % config.num_kv_heads == 0

    @assert config.hidden_size > 0

    @assert config.num_layers > 0

    @assert config.vocab_size > 0

    @assert config.max_sequence_length > 0

    @assert config.learning_rate > 0

    return true

end


function parameter_count(model)

    return sum(length, Flux.trainables(model))

end


4. Numerical computation engine
Core/Numerics.jl
function stable_softmax(x; dims=1)

    shifted = x .- maximum(x, dims=dims)

    ex = exp.(shifted)

    return ex ./ sum(ex, dims=dims)

end


function logsumexp(x; dims=1)

    m = maximum(x, dims=dims)

    return m .+ log.(
        sum(exp.(x .- m), dims=dims)
    )

end


function stable_logsoftmax(x; dims=1)

    return x .- logsumexp(x, dims=dims)

end


function silu(x)

    return x ./ (1f0 .+ exp.(-x))

end


function gelu(x)

    return 0.5f0 .* x .* (
        1f0 .+ tanh.(
            sqrt(2f0 / π) .* (
                x .+ 0.044715f0 .* x.^3
            )
        )
    )

end


function causal_mask(sequence_length)

    return [
        i >= j ? 0f0 : -1f9
        for i in 1:sequence_length,
            j in 1:sequence_length
    ]

end


function parameter_statistics(model)

    parameters = vcat([
        vec(Float64.(p))
        for p in Flux.trainables(model)
    ]...)

    return Dict(
        "parameters" => length(parameters),
        "mean" => mean(parameters),
        "std" => std(parameters),
        "minimum" => minimum(parameters),
        "maximum" => maximum(parameters)
    )

end


5. Neural weight initialisation
Core/Initialisation.jl
function xavier_uniform(input, output)

    limit = sqrt(
        6f0 / (input + output)
    )

    return rand(Float32, output, input) .*
        (2f0 * limit) .- limit

end


function normal_initialise(rows, columns; std=0.02f0)

    return randn(Float32, rows, columns) .* std

end


function initialise_bias(size)

    return zeros(Float32, size)

end


function initialise_embedding(vocabulary, dimensions)

    return normal_initialise(
        dimensions,
        vocabulary
    )

end


6. Native tokenizer
Tokenizer/ByteTokenizer.jl

Start with a deterministic byte-level tokenizer. This provides a working baseline before introducing a trained BPE vocabulary.
struct ByteTokenizer

    vocabulary_size::Int

    bos_token::Int

    eos_token::Int

    unknown_token::Int

end


function ByteTokenizer()

    ByteTokenizer(
        258,
        257,
        258,
        0
    )

end


function encode(
    tokenizer::ByteTokenizer,
    text::AbstractString;
    add_bos=false,
    add_eos=false
)

    tokens = Int[]

    if add_bos
        push!(tokens, tokenizer.bos_token)
    end

    for byte in codeunits(text)

        push!(tokens, Int(byte) + 1)

    end

    if add_eos
        push!(tokens, tokenizer.eos_token)
    end

    return tokens

end


function decode(
    tokenizer::ByteTokenizer,
    tokens
)

    bytes = UInt8[]

    for token in tokens

        if 1 <= token <= 256

            push!(bytes, UInt8(token - 1))

        end

    end

    return String(bytes)

end


function tokenizer_statistics(tokenizer, text)

    tokens = encode(tokenizer, text)

    frequencies = Dict{Int,Int}()

    for token in tokens

        frequencies[token] =
            get(frequencies, token, 0) + 1

    end

    return Dict(
        "token_count" => length(tokens),
        "unique_tokens" => length(frequencies),
        "vocabulary_size" => tokenizer.vocabulary_size
    )

end


7. Embedding engine
Architecture/Embeddings.jl
struct TokenEmbedding

    weight::Matrix{Float32}

end

Flux.@layer TokenEmbedding


function TokenEmbedding(config::NeuralConfig)

    TokenEmbedding(
        initialise_embedding(
            config.vocab_size,
            config.hidden_size
        )
    )

end


function (embedding::TokenEmbedding)(tokens)

    sequence_length, batch_size = size(tokens)

    output = embedding.weight[
        :,
        vec(tokens)
    ]

    return reshape(
        output,
        size(embedding.weight, 1),
        sequence_length,
        batch_size
    )

end


8. Rotary positional embeddings
Architecture/RoPE.jl

RoPE provides position-dependent rotation of query and key representations.
function apply_rope(x; theta=10000f0)

    dimensions, sequence_length, batch_size = size(x)

    @assert dimensions % 2 == 0

    half = dimensions ÷ 2

    batches = [

        begin

            tokens = [

                begin

                    pairs = [

                        begin

                            frequency =
                                theta^(
                                    -2f0 * (i - 1) /
                                    dimensions
                                )

                            angle = (position - 1) * frequency

                            c = cos(angle)
                            s = sin(angle)

                            a = x[2i-1, position, b]
                            z = x[2i, position, b]

                            reshape(
                                Float32[
                                    a*c - z*s,
                                    a*s + z*c
                                ],
                                2,
                                1
                            )

                        end

                        for i in 1:half
                    ]

                    vcat(pairs...)

                end

                for position in 1:sequence_length
            ]

            hcat(tokens...)

        end

        for b in 1:batch_size
    ]

    return cat(
        [
            reshape(z, dimensions, sequence_length, 1)
            for z in batches
        ]...;
        dims=3
    )

end


9. RMS normalisation
Architecture/Normalization.jl
struct RMSNorm

    weight::Vector{Float32}

    epsilon::Float32

end

Flux.@layer RMSNorm


function RMSNorm(dimensions; epsilon=1f-6)

    RMSNorm(
        ones(Float32, dimensions),
        epsilon
    )

end


function (norm::RMSNorm)(x)

    variance = mean(
        x .^ 2,
        dims=1
    )

    normalised = x ./ sqrt.(
        variance .+ norm.epsilon
    )

    return normalised .*
        reshape(norm.weight, :, 1, 1)

end


10. Multi-head attention engine
Architecture/Attention.jl

This implementation supports grouped-query attention, where multiple query heads share key/value heads.
struct MultiHeadAttention

    Wq::Matrix{Float32}

    Wk::Matrix{Float32}

    Wv::Matrix{Float32}

    Wo::Matrix{Float32}

    num_heads::Int

    num_kv_heads::Int

    head_dimension::Int

    rope_theta::Float32

end

Flux.@layer MultiHeadAttention


function MultiHeadAttention(config::NeuralConfig)

    h = config.hidden_size

    dh = h ÷ config.num_heads

    kv_dimensions = config.num_kv_heads * dh

    MultiHeadAttention(

        xavier_uniform(h, h),

        xavier_uniform(h, kv_dimensions),

        xavier_uniform(h, kv_dimensions),

        xavier_uniform(h, h),

        config.num_heads,

        config.num_kv_heads,

        dh,

        config.rope_theta

    )

end


function attention_projection(W, x)

    h = size(W, 2)

    return reshape(
        W * reshape(x, size(x, 1), :),
        size(W, 1),
        size(x, 2),
        size(x, 3)
    )

end


function attention_head(
    q,
    k,
    v;
    causal=true
)

    dimension = size(q, 1)

    scores = transpose(q) * k

    scores ./= sqrt(Float32(dimension))

    if causal

        scores .+= causal_mask(size(scores, 1))

    end

    probabilities = stable_softmax(
        scores,
        dims=2
    )

    return v * transpose(probabilities)

end


function (attention::MultiHeadAttention)(x)

    h, sequence_length, batch_size = size(x)

    q = attention_projection(
        attention.Wq,
        x
    )

    k = attention_projection(
        attention.Wk,
        x
    )

    v = attention_projection(
        attention.Wv,
        x
    )

    q = apply_rope(
        q;
        theta=attention.rope_theta
    )

    k = apply_rope(
        k;
        theta=attention.rope_theta
    )

    dh = attention.head_dimension

    heads_per_kv = div(
        attention.num_heads,
        attention.num_kv_heads
    )

    batch_outputs = [

        begin

            head_outputs = [

                begin

                    kv_head = div(
                        head - 1,
                        heads_per_kv
                    ) + 1

                    q_range = (
                        (head-1)*dh+1
                    ):(head*dh)

                    kv_range = (
                        (kv_head-1)*dh+1
                    ):(kv_head*dh)

                    attention_head(
                        q[q_range, :, b],
                        k[kv_range, :, b],
                        v[kv_range, :, b]
                    )

                end

                for head in 1:attention.num_heads
            ]

            cat(head_outputs...; dims=1)

        end

        for b in 1:batch_size
    ]

    combined = cat(
        [
            reshape(
                output,
                h,
                sequence_length,
                1
            )
            for output in batch_outputs
        ]...;
        dims=3
    )

    return attention_projection(
        attention.Wo,
        combined
    )

end


11. SwiGLU feed-forward network
Architecture/FeedForward.jl
struct FeedForward

    gate::Matrix{Float32}

    up::Matrix{Float32}

    down::Matrix{Float32}

end

Flux.@layer FeedForward


function FeedForward(config::NeuralConfig)

    h = config.hidden_size

    intermediate = config.intermediate_size

    FeedForward(

        xavier_uniform(h, intermediate),

        xavier_uniform(h, intermediate),

        xavier_uniform(intermediate, h)

    )

end


function (network::FeedForward)(x)

    original_shape = size(x)

    flattened = reshape(
        x,
        size(x, 1),
        :
    )

    gate = network.gate * flattened

    up = network.up * flattened

    hidden = silu.(gate) .* up

    output = network.down * hidden

    return reshape(
        output,
        original_shape
    )

end


12. Transformer block
Architecture/Transformer.jl
struct TransformerBlock

    attention_norm::RMSNorm

    attention::MultiHeadAttention

    feedforward_norm::RMSNorm

    feedforward::FeedForward

end

Flux.@layer TransformerBlock


function TransformerBlock(config)

    TransformerBlock(

        RMSNorm(config.hidden_size),

        MultiHeadAttention(config),

        RMSNorm(config.hidden_size),

        FeedForward(config)

    )

end


function (block::TransformerBlock)(x)

    attention_output = block.attention(
        block.attention_norm(x)
    )

    x = x .+ attention_output

    feedforward_output = block.feedforward(
        block.feedforward_norm(x)
    )

    return x .+ feedforward_output

end


struct TransformerStack

    blocks::Vector{TransformerBlock}

end

Flux.@layer TransformerStack


function TransformerStack(config)

    TransformerStack([
        TransformerBlock(config)
        for _ in 1:config.num_layers
    ])

end


function (stack::TransformerStack)(x)

    for block in stack.blocks

        x = block(x)

    end

    return x

end


13. Complete AARDVARK NEURAL model
Architecture/LanguageModel.jl
struct AardvarkLLM

    config::NeuralConfig

    embedding::TokenEmbedding

    transformer::TransformerStack

    final_norm::RMSNorm

    output_projection::Matrix{Float32}

end

Flux.@layer AardvarkLLM


function AardvarkLLM(config::NeuralConfig)

    validate_config(config)

    Random.seed!(config.seed)

    return AardvarkLLM(

        config,

        TokenEmbedding(config),

        TransformerStack(config),

        RMSNorm(config.hidden_size),

        xavier_uniform(
            config.hidden_size,
            config.vocab_size
        )

    )

end


function forward(
    model::AardvarkLLM,
    tokens
)

    x = model.embedding(tokens)

    x = model.transformer(x)

    x = model.final_norm(x)

    h = model.config.hidden_size

    logits = model.output_projection *
        reshape(x, h, :)

    return reshape(
        logits,
        model.config.vocab_size,
        size(tokens, 1),
        size(tokens, 2)
    )

end


function (model::AardvarkLLM)(tokens)

    return forward(model, tokens)

end


14. Language modelling loss
Learning/Loss.jl

The fundamental training objective is next-token prediction.
function language_loss(logits, targets)

    vocabulary_size = size(logits, 1)

    predictions = reshape(
        logits,
        vocabulary_size,
        :
    )

    labels = vec(targets)

    log_probabilities = stable_logsoftmax(
        predictions,
        dims=1
    )

    count = length(labels)

    return -sum(
        log_probabilities[labels[i], i]
        for i in 1:count
    ) / count

end


function accuracy(logits, targets)

    predictions = reshape(
        logits,
        size(logits, 1),
        :
    )

    predicted_tokens = [
        argmax(predictions[:, i])
        for i in axes(predictions, 2)
    ]

    labels = vec(targets)

    return mean(
        predicted_tokens .== labels
    )

end


15. Dataset and sequence processing
Data/Dataset.jl
function load_text_dataset(path::String)

    isfile(path) ||
        throw(ArgumentError("Dataset does not exist"))

    return read(path, String)

end


function prepare_dataset(
    tokenizer::ByteTokenizer,
    text::String
)

    tokens = encode(
        tokenizer,
        text;
        add_bos=true,
        add_eos=true
    )

    return Int.(tokens)

end


function split_dataset(tokens; train_ratio=0.9)

    split_point = floor(
        Int,
        length(tokens) * train_ratio
    )

    return (
        tokens[1:split_point],
        tokens[split_point+1:end]
    )

end


16. Batch generation
Data/Batching.jl
function create_batch(
    tokens,
    batch_size,
    sequence_length;
    rng=Random.default_rng()
)

    maximum_start = length(tokens) -
        sequence_length

    maximum_start >= 1 ||
        throw(ArgumentError("Dataset too small"))

    starts = rand(
        rng,
        1:maximum_start,
        batch_size
    )

    inputs = hcat([
        tokens[
            start:start+sequence_length-1
        ]
        for start in starts
    ]...)

    targets = hcat([
        tokens[
            start+1:start+sequence_length
        ]
        for start in starts
    ]...)

    return (
        Matrix{Int}(inputs),
        Matrix{Int}(targets)
    )

end


17. Optimisation engine
Learning/Optimizer.jl
function create_optimizer(config)

    return Flux.setup(
        Flux.AdamW(
            config.learning_rate,
            (0.9, 0.999),
            config.weight_decay
        ),
        nothing
    )

end


function clip_gradients!(gradients, maximum_norm)

    total_norm = sqrt(
        sum(
            sum(abs2, p)
            for p in Flux.trainables(gradients)
        )
    )

    if total_norm > maximum_norm

        scale = maximum_norm / (total_norm + 1f-8)

        for parameter in Flux.trainables(gradients)

            parameter .*= scale

        end

    end

    return total_norm

end


For the training implementation below, use Flux's supported optimiser state interface directly rather than the illustrative optimiser constructor above.
18. Training engine
Training/Trainer.jl
mutable struct TrainingState

    step::Int

    epoch::Int

    training_loss::Vector{Float64}

    validation_loss::Vector{Float64}

    learning_rate::Float64

    start_time::DateTime

end


function TrainingState(config)

    TrainingState(
        0,
        0,
        Float64[],
        Float64[],
        config.learning_rate,
        now()
    )

end


function train_step!(
    model,
    optimiser_state,
    inputs,
    targets,
    config
)

    loss, gradients = Zygote.withgradient(
        model
    ) do current_model

        logits = forward(
            current_model,
            inputs
        )

        language_loss(
            logits,
            targets
        )

    end

    grads = gradients[1]

    isnothing(grads) &&
        error("Gradient calculation failed")

    Flux.update!(
        optimiser_state,
        model,
        grads
    )

    return Float64(loss)

end


function train!(
    model::AardvarkLLM,
    tokens;
    epochs=model.config.epochs,
    steps_per_epoch=100
)

    config = model.config

    optimiser_state = Flux.setup(
        Flux.Adam(
            config.learning_rate
        ),
        model
    )

    state = TrainingState(config)

    rng = MersenneTwister(config.seed)

    println("AARDVARK NEURAL TRAINING ENGINE")
    println("--------------------------------")

    println(
        "Parameters: ",
        parameter_count(model)
    )

    for epoch in 1:epochs

        epoch_losses = Float64[]

        for step in 1:steps_per_epoch

            inputs, targets = create_batch(
                tokens,
                config.batch_size,
                config.max_sequence_length;
                rng=rng
            )

            loss = train_step!(
                model,
                optimiser_state,
                inputs,
                targets,
                config
            )

            push!(epoch_losses, loss)

            state.step += 1

        end

        state.epoch = epoch

        average_loss = mean(epoch_losses)

        push!(
            state.training_loss,
            average_loss
        )

        @printf(
            "Epoch %d | Loss %.6f | Steps %d\n",
            epoch,
            average_loss,
            state.step
        )

    end

    return (
        model=model,
        optimiser=optimiser_state,
        state=state
    )

end


19. Inference and token sampling
Inference/Sampling.jl
function sample_token(
    logits;
    temperature=0.8,
    top_k=40,
    rng=Random.default_rng()
)

    temperature > 0 ||
        throw(ArgumentError("Temperature must be positive"))

    scores = vec(logits) ./ temperature

    k = min(
        top_k,
        length(scores)
    )

    indices = partialsortperm(
        scores,
        1:k;
        rev=true
    )

    probabilities = stable_softmax(
        scores[indices]
    )

    threshold = rand(rng)

    cumulative = 0.0

    for i in eachindex(probabilities)

        cumulative += probabilities[i]

        if threshold <= cumulative

            return indices[i]

        end

    end

    return indices[end]

end


function nucleus_sample(
    logits;
    temperature=0.8,
    top_p=0.9
)

    0 < top_p <= 1 ||
        throw(ArgumentError("Invalid top_p"))

    scores = vec(logits) ./ temperature

    order = sortperm(
        scores;
        rev=true
    )

    probabilities = stable_softmax(
        scores[order]
    )

    cumulative = cumsum(probabilities)

    cutoff = findfirst(
        x -> x >= top_p,
        cumulative
    )

    cutoff = isnothing(cutoff) ?
        length(order) : cutoff

    selected = order[1:cutoff]

    distribution = stable_softmax(
        scores[selected]
    )

    index = sample_token(
        log.(distribution);
        temperature=1.0,
        top_k=length(selected)
    )

    return selected[index]

end


20. Text generation
Inference/Generation.jl
function generate(
    model::AardvarkLLM,
    tokenizer::ByteTokenizer,
    prompt::String;
    max_new_tokens=200,
    temperature=0.8,
    top_k=40,
    top_p=nothing,
    rng=Random.default_rng()
)

    tokens = encode(
        tokenizer,
        prompt;
        add_bos=true
    )

    for step in 1:max_new_tokens

        context_length = min(
            length(tokens),
            model.config.max_sequence_length
        )

        context = tokens[
            end-context_length+1:end
        ]

        input = reshape(
            context,
            :,
            1
        )

        logits = forward(
            model,
            input
        )

        next_logits = logits[
            :,
            end,
            1
        ]

        next_token = if isnothing(top_p)

            sample_token(
                next_logits;
                temperature=temperature,
                top_k=top_k,
                rng=rng
            )

        else

            nucleus_sample(
                next_logits;
                temperature=temperature,
                top_p=top_p
            )

        end

        push!(
            tokens,
            next_token
        )

        next_token == tokenizer.eos_token &&
            break

    end

    return decode(
        tokenizer,
        tokens
    )

end


21. Model persistence
Training/Checkpoint.jl
function save_checkpoint(
    path,
    model;
    optimiser=nothing,
    training_state=nothing
)

    mkpath(dirname(abspath(path)))

    open(path, "w") do io

        serialize(
            io,
            Dict(
                "model" => model,
                "optimiser" => optimiser,
                "training_state" => training_state,
                "timestamp" => now(),
                "version" => "1.0"
            )
        )

    end

    println("Checkpoint saved: ", path)

end


function load_checkpoint(path)

    isfile(path) ||
        throw(ArgumentError("Checkpoint not found"))

    return open(deserialize, path)

end


22. Evaluation engine
Evaluation/Metrics.jl
function perplexity(loss)

    return exp(loss)

end


function evaluate(
    model,
    tokens;
    batches=20
)

    config = model.config

    losses = Float64[]

    for i in 1:batches

        inputs, targets = create_batch(
            tokens,
            config.batch_size,
            config.max_sequence_length
        )

        logits = forward(
            model,
            inputs
        )

        loss = language_loss(
            logits,
            targets
        )

        push!(
            losses,
            Float64(loss)
        )

    end

    average_loss = mean(losses)

    return Dict(
        "cross_entropy" => average_loss,
        "perplexity" => perplexity(average_loss),
        "batches" => batches
    )

end


23. Initialisation and execution
Create scripts/train.jl.
using AardvarkNeural

config = NeuralConfig(
    model_name="AARDVARK-NEURAL-NANO",
    vocab_size=258,
    hidden_size=256,
    intermediate_size=768,
    num_layers=6,
    num_heads=8,
    num_kv_heads=4,
    max_sequence_length=512,
    batch_size=4,
    epochs=5
)

tokenizer = ByteTokenizer()

text = load_text_dataset(
    "data/training.txt"
)

tokens = prepare_dataset(
    tokenizer,
    text
)

train_tokens, validation_tokens =
    split_dataset(tokens)

model = AardvarkLLM(config)

println("AARDVARK NEURAL")
println("Initialising model...")

println(
    "Parameter count: ",
    parameter_count(model)
)

result = train!(
    model,
    train_tokens;
    epochs=config.epochs,
    steps_per_epoch=100
)

save_checkpoint(
    "checkpoints/aardvark_nano.bin",
    model;
    optimiser=result.optimiser,
    training_state=result.state
)

println("Training complete.")


24. Testing framework
Create test/runtests.jl.
using Test
using AardvarkNeural
using Random

@testset "AARDVARK NEURAL CORE" begin

    config = NeuralConfig(
        vocab_size=258,
        hidden_size=64,
        intermediate_size=128,
        num_layers=2,
        num_heads=4,
        num_kv_heads=2,
        max_sequence_length=32,
        batch_size=2
    )

    @test validate_config(config)

    model = AardvarkLLM(config)

    @test parameter_count(model) > 0

    tokens = rand(
        1:258,
        16,
        2
    )

    logits = forward(
        model,
        tokens
    )

    @test size(logits) == (258, 16, 2)

    @test all(isfinite, logits)

    targets = rand(
        1:258,
        16,
        2
    )

    loss = language_loss(
        logits,
        targets
    )

    @test isfinite(loss)

    tokenizer = ByteTokenizer()

    original = "AARDVARK NEURAL"

    encoded = encode(
        tokenizer,
        original
    )

    decoded = decode(
        tokenizer,
        encoded
    )

    @test original == decoded

end



