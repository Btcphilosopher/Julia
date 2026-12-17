using Random
using LinearAlgebra

# ============================================================
# PURE ML VIDEO RECOMMENDATION ENGINE
# Bayesian Personalised Ranking (BPR)
# ============================================================

mutable struct BPRModel
    user_embeddings::Matrix{Float64}
    video_embeddings::Matrix{Float64}
    user_bias::Vector{Float64}
    video_bias::Vector{Float64}
    factors::Int
end


# ============================================================
# MODEL INITIALISATION
# ============================================================

function create_model(
    number_of_users::Int,
    number_of_videos::Int;
    factors::Int = 64,
    seed::Int = 42
)
    rng = MersenneTwister(seed)

    user_embeddings =
        randn(rng, factors, number_of_users) .* 0.05

    video_embeddings =
        randn(rng, factors, number_of_videos) .* 0.05

    user_bias = zeros(number_of_users)
    video_bias = zeros(number_of_videos)

    return BPRModel(
        user_embeddings,
        video_embeddings,
        user_bias,
        video_bias,
        factors
    )
end


# ============================================================
# PREDICTION
# ============================================================

function predict(
    model::BPRModel,
    user_id::Int,
    video_id::Int
)
    user_vector =
        model.user_embeddings[:, user_id]

    video_vector =
        model.video_embeddings[:, video_id]

    return dot(user_vector, video_vector) +
           model.user_bias[user_id] +
           model.video_bias[video_id]
end


# ============================================================
# BUILD USER VIEWING HISTORY
# ============================================================

function build_user_history(interactions)
    history = Dict{Int, Set{Int}}()

    for (user_id, video_id) in interactions
        if !haskey(history, user_id)
            history[user_id] = Set{Int}()
        end

        push!(history[user_id], video_id)
    end

    return history
end


# ============================================================
# BPR TRAINING
#
# Each training example:
# User U prefers video A over video B.
#
# A = watched/interacted-with video
# B = randomly sampled unseen video
#
# The model learns to rank A above B.
# ============================================================

function train!(
    model::BPRModel,
    interactions;
    epochs::Int = 30,
    learning_rate::Float64 = 0.01,
    regularisation::Float64 = 0.002,
    seed::Int = 123
)

    rng = MersenneTwister(seed)

    number_of_videos =
        size(model.video_embeddings, 2)

    history = build_user_history(interactions)

    println("Starting BPR training...")
    println("Training interactions: ", length(interactions))
    println("Embedding dimensions: ", model.factors)

    for epoch in 1:epochs

        total_loss = 0.0
        trained_examples = 0

        shuffled_indices =
            randperm(rng, length(interactions))

        for index in shuffled_indices

            user_id, positive_video =
                interactions[index]

            user_history = history[user_id]

            # Skip users who have interacted with every video.
            if length(user_history) >= number_of_videos
                continue
            end

            # Sample a negative video.
            negative_video = rand(rng, 1:number_of_videos)

            while negative_video in user_history
                negative_video = rand(
                    rng,
                    1:number_of_videos
                )
            end

            # Retrieve embeddings.
            p = model.user_embeddings[:, user_id]

            q_positive =
                model.video_embeddings[:, positive_video]

            q_negative =
                model.video_embeddings[:, negative_video]

            # Calculate ranking difference.
            positive_score = predict(
                model,
                user_id,
                positive_video
            )

            negative_score = predict(
                model,
                user_id,
                negative_video
            )

            difference =
                positive_score - negative_score

            # BPR gradient.
            gradient =
                1.0 / (1.0 + exp(clamp(difference, -50, 50)))

            # Calculate loss.
            total_loss += log1p(
                exp(clamp(-difference, -50, 50))
            )

            # Preserve original user embedding.
            old_p = copy(p)

            # Update user embedding.
            model.user_embeddings[:, user_id] .+=
                learning_rate .* (
                    gradient .* (q_positive - q_negative) .-
                    regularisation .* p
                )

            # Update positive video embedding.
            model.video_embeddings[:, positive_video] .+=
                learning_rate .* (
                    gradient .* old_p .-
                    regularisation .* q_positive
                )

            # Update negative video embedding.
            model.video_embeddings[:, negative_video] .+=
                learning_rate .* (
                    -gradient .* old_p .-
                    regularisation .* q_negative
                )

            # Update biases.
            model.video_bias[positive_video] +=
                learning_rate * (
                    gradient -
                    regularisation *
                    model.video_bias[positive_video]
                )

            model.video_bias[negative_video] +=
                learning_rate * (
                    -gradient -
                    regularisation *
                    model.video_bias[negative_video]
                )

            model.user_bias[user_id] +=
                learning_rate * (
                    -regularisation *
                    model.user_bias[user_id]
                )

            trained_examples += 1
        end

        average_loss =
            trained_examples > 0 ?
            total_loss / trained_examples : 0.0

        println(
            "Epoch ",
            epoch,
            " | Loss: ",
            round(average_loss, digits=6),
            " | Examples: ",
            trained_examples
        )
    end

    println("Training completed.")

    return model
end


# ============================================================
# VIDEO RECOMMENDATION
# ============================================================

function recommend(
    model::BPRModel,
    user_id::Int,
    number_of_recommendations::Int = 20;
    exclude_seen::Bool = true,
    history = nothing
)

    number_of_videos =
        size(model.video_embeddings, 2)

    recommendations =
        Vector{Tuple{Int, Float64}}()

    for video_id in 1:number_of_videos

        # Exclude previously watched videos.
        if exclude_seen && history !== nothing
            if haskey(history, user_id)
                if video_id in history[user_id]
                    continue
                end
            end
        end

        score = predict(
            model,
            user_id,
            video_id
        )

        push!(
            recommendations,
            (video_id, score)
        )
    end

    sort!(
        recommendations,
        by = x -> x[2],
        rev = true
    )

    return recommendations[
        1:min(number_of_recommendations,
              length(recommendations))
    ]
end


# ============================================================
# ONLINE LEARNING
#
# Incorporate a new positive interaction.
# ============================================================

function learn_interaction!(
    model::BPRModel,
    user_id::Int,
    video_id::Int;
    learning_rate::Float64 = 0.005
)

    number_of_videos =
        size(model.video_embeddings, 2)

    negative_video =
        rand(1:number_of_videos)

    while negative_video == video_id
        negative_video = rand(1:number_of_videos)
    end

    p = copy(model.user_embeddings[:, user_id])

    q_positive =
        copy(model.video_embeddings[:, video_id])

    q_negative =
        copy(model.video_embeddings[:, negative_video])

    difference =
        predict(model, user_id, video_id) -
        predict(model, user_id, negative_video)

    gradient =
        1.0 / (1.0 + exp(clamp(difference, -50, 50)))

    model.user_embeddings[:, user_id] .+=
        learning_rate .* gradient .* (
            q_positive - q_negative
        )

    model.video_embeddings[:, video_id] .+=
        learning_rate .* gradient .* p

    model.video_embeddings[:, negative_video] .-=
        learning_rate .* gradient .* p

    return model
end


# ============================================================
# SYNTHETIC TRAINING DATA
# ============================================================

function generate_demo_data(
    number_of_users::Int = 1000,
    number_of_videos::Int = 5000;
    interactions_per_user::Int = 30,
    seed::Int = 42
)

    rng = MersenneTwister(seed)

    interactions =
        Vector{Tuple{Int, Int}}()

    for user_id in 1:number_of_users

        watched_videos =
            randperm(rng, number_of_videos)

        for video_id in watched_videos[
            1:interactions_per_user
        ]

            push!(
                interactions,
                (user_id, video_id)
            )
        end
    end

    return interactions
end


# ============================================================
# EXECUTION
# ============================================================

function main()

    println("======================================")
    println("PURE ML VIDEO RECOMMENDATION ENGINE")
    println("======================================")

    number_of_users = 1000
    number_of_videos = 5000

    # Generate demonstration data.
    interactions = generate_demo_data(
        number_of_users,
        number_of_videos
    )

    # Create model.
    model = create_model(
        number_of_users,
        number_of_videos;
        factors = 64
    )

    # Train model.
    train!(
        model,
        interactions;
        epochs = 30,
        learning_rate = 0.01,
        regularisation = 0.002
    )

    # Build history.
    history = build_user_history(interactions)

    # Generate recommendations.
    user_id = 1

    results = recommend(
        model,
        user_id,
        20;
        history = history
    )

    println("\nRecommendations for user ", user_id)

    for (video_id, score) in results
        println(
            "Video: ",
            video_id,
            " | ML Score: ",
            round(score, digits=5)
        )
    end

    # Demonstrate online learning.
    learn_interaction!(
        model,
        user_id,
        100
    )

    println("\nOnline learning update completed.")

end


main()

