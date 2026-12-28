# 只有一个静态链接的可执行文件和网页。模型和字体很大又很少变，放在镜像外面挂进来，见 compose.yml。
FROM scratch
COPY heart /heart
COPY web /web
ENV HEART_ADDR=:8080 HEART_DB=/data/heart.db HEART_WEB=/web HEART_FONTS=/fonts TZ=Asia/Shanghai
EXPOSE 8080
USER 1000:1000
ENTRYPOINT ["/heart"]
