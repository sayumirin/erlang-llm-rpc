# A local Jenkins that runs this repository's Jenkinsfile.
# The pipeline's Docker agent needs the docker CLI and the host's Docker
# socket, so Jenkins runs as root here. For local use only.
FROM jenkins/jenkins:2.580.3-lts-jdk21

USER root
COPY --from=docker:28.4.0-cli /usr/local/bin/docker /usr/local/bin/docker

RUN jenkins-plugin-cli --plugins \
    configuration-as-code job-dsl workflow-aggregator docker-workflow \
    git junit pipeline-stage-view

# Skip the setup wizard; the job comes from casc.yaml.
ENV JAVA_OPTS="-Djenkins.install.runSetupWizard=false"
ENV CASC_JENKINS_CONFIG=/usr/share/jenkins/casc.yaml
COPY casc.yaml /usr/share/jenkins/casc.yaml
